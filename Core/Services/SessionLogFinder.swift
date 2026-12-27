import Darwin
import Foundation

/// Lists session logs below one provider folder. A single directory walk
/// returns names, sizes and modification times, so unchanged logs are
/// recognized without opening or querying them again.
struct SessionLogFinder {
    struct File {
        let path: String
        /// Path below the root, used to identify the log without storing it.
        let relativePath: String
        let size: Int
        let modified: Date
    }

    struct Result {
        var files: [File] = []
        /// False when any folder could not be read. Missing logs must then not
        /// be treated as deleted.
        var isComplete = true
    }

    /// Lowercase file extensions to include.
    let extensions: Set<String>
    /// When not empty, a log must be inside a folder with one of these names.
    let folders: Set<String>
    let skipsHiddenItems: Bool

    func find(in root: String) throws -> Result {
        guard let start = strdup(root) else { throw CocoaError(.fileReadUnknown) }
        defer { free(start) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let walk = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { fts_close(walk) }

        let prefixLength = root.utf8.count + 1
        var result = Result()
        var visited = 0
        errno = 0
        while let entry = fts_read(walk) {
            visited += 1
            if visited % 256 == 0 { try Task.checkCancellation() }
            let isRoot = entry.pointee.fts_level == 0
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                if !isRoot, (skipsHiddenItems && Self.isHidden(entry)) || Self.isPackage(entry) {
                    fts_set(walk, entry, FTS_SKIP)
                }
            case FTS_F:
                guard !isRoot, !(skipsHiddenItems && Self.isHidden(entry)), let status = entry.pointee.fts_statp,
                    let name = Self.name(entry, endingWith: extensions)
                else { continue }
                let path = String(cString: entry.pointee.fts_path)
                let relativePath = String(decoding: path.utf8.dropFirst(prefixLength), as: UTF8.self)
                if !folders.isEmpty {
                    let parents = relativePath.dropLast(name.count).split(separator: "/")
                    guard parents.contains(where: { folders.contains(String($0)) }) else { continue }
                }
                let time = status.pointee.st_mtimespec
                result.files.append(
                    File(
                        path: path, relativePath: relativePath, size: Int(status.pointee.st_size),
                        modified: Date(
                            timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)))
            case FTS_DNR, FTS_ERR, FTS_NS:
                result.isComplete = false
            default:
                break  // Symbolic links are never followed.
            }
            errno = 0
        }
        if errno != 0 { result.isComplete = false }
        return result
    }

    private static func isHidden(_ entry: UnsafeMutablePointer<FTSENT>) -> Bool {
        if firstCharacter(entry) == UInt8(ascii: ".") { return true }
        return entry.pointee.fts_statp.map { $0.pointee.st_flags & UInt32(UF_HIDDEN) != 0 } ?? false
    }

    private static func firstCharacter(_ entry: UnsafeMutablePointer<FTSENT>) -> UInt8 {
        guard entry.pointee.fts_namelen > 0 else { return 0 }
        let start = entry.pointee.fts_path.advanced(
            by: Int(entry.pointee.fts_pathlen) - Int(entry.pointee.fts_namelen))
        return UInt8(bitPattern: start.pointee)
    }

    /// Package types are registered by extension; plain folders need no lookup.
    private static func isPackage(_ entry: UnsafeMutablePointer<FTSENT>) -> Bool {
        let length = Int(entry.pointee.fts_namelen)
        let start = entry.pointee.fts_path.advanced(by: Int(entry.pointee.fts_pathlen) - length)
        guard length > 2, memchr(start.advanced(by: 1), Int32(UInt8(ascii: ".")), length - 1) != nil else {
            return false
        }
        let url = URL(fileURLWithPath: String(cString: entry.pointee.fts_path), isDirectory: true)
        return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }

    /// Compares the extension in place, so a name becomes a String only when
    /// the file is a log.
    private static func name(_ entry: UnsafeMutablePointer<FTSENT>, endingWith extensions: Set<String>) -> String? {
        let length = Int(entry.pointee.fts_namelen)
        let start = entry.pointee.fts_path.advanced(by: Int(entry.pointee.fts_pathlen) - length)
        let matches = extensions.contains { suffix in
            let count = suffix.utf8.count
            guard length > count + 1, start[length - count - 1] == CChar(bitPattern: UInt8(ascii: ".")) else {
                return false
            }
            return strncasecmp(start.advanced(by: length - count), suffix, count) == 0
        }
        return matches ? String(cString: start) : nil
    }
}
