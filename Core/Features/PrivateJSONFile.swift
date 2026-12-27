import Darwin
import Foundation

enum PrivateJSONFile {
    static func read<Value: Decodable>(
        _ type: Value.Type, from url: URL, maximumBytes: Int = 4_194_304
    ) throws -> Value? {
        guard let data = try contents(of: url, maximumBytes: maximumBytes) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    /// Check the opened file rather than trusting a path that could change
    /// between the size check and the actual read.
    private static func contents(of url: URL, maximumBytes: Int) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size >= 0, info.st_size <= maximumBytes
        else { throw CocoaError(.fileReadCorruptFile) }
        let data = try file.read(upToCount: Int(info.st_size)) ?? Data()
        guard data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    /// Keep the original bytes for the previous app version, including fields
    /// that the current decoder might not recognize. Never replace another file.
    static func preserve(_ url: URL, at backup: URL, maximumBytes: Int) throws {
        guard let data = try contents(of: url, maximumBytes: maximumBytes) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        if let existing = try contents(of: backup, maximumBytes: maximumBytes) {
            guard existing == data else { throw CocoaError(.fileWriteFileExists) }
            return
        }
        try writeData(data, to: backup, replace: false)
    }

    static func write<Value: Encodable>(_ value: Value, to url: URL, maximumBytes: Int = 4_194_304) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try writeData(data, to: url, replace: true)
    }

    private static func writeData(_ data: Data, to url: URL, replace: Bool) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".quotai-\(UUID().uuidString).tmp")
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        // Both files are in the same directory; POSIX rename atomically replaces
        // the destination without creating a readable intermediate data file.
        let result = replace ? rename(temporary.path, url.path) : link(temporary.path, url.path)
        guard result == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// A torn final line must not absorb the first good sample after restart.
    static func appendLines<Value: Encodable>(
        _ values: [Value], to url: URL, maximumBytes: Int = 4_194_304
    ) throws {
        guard !values.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for value in values {
            data.append(try encoder.encode(value))
            data.append(0x0A)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let descriptor = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_nlink == 1, info.st_size >= 0
        else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if info.st_size > 0 {
            var last: UInt8 = 0
            var count: Int
            repeat { count = pread(descriptor, &last, 1, info.st_size - 1) } while count < 0 && errno == EINTR
            guard count == 1 else { throw CocoaError(.fileReadCorruptFile) }
            if last != 0x0A { data.insert(0x0A, at: 0) }
        }
        guard data.count <= maximumBytes, info.st_size <= maximumBytes - data.count else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        if info.st_mode & 0o777 != 0o600, fchmod(descriptor, 0o600) != 0 {
            throw CocoaError(.fileWriteNoPermission)
        }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// Skips a line that was cut off, for example by a power failure.
    static func readLines<Value: Decodable>(
        _ type: Value.Type, from url: URL, maximumBytes: Int = 4_194_304
    ) throws -> [Value] {
        guard let data = try contents(of: url, maximumBytes: maximumBytes) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(type, from: $0) }
    }
}
