import Foundation

/// Account model entitlement is independent of the remaining quota fraction.
public enum AntigravityModelAvailability: String, Codable, Equatable, Sendable {
    case available
    case unavailable
    case unknown
}

public enum AntigravityModelAccessParser {
    static func cliAvailability(
        data: Data?
    ) -> (thirdParty: AntigravityModelAvailability, argon: AntigravityModelAvailability) {
        guard let data, let ids = cliModelIDs(data), !ids.isEmpty,
            ids.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) })
        else { return (.unknown, .unknown) }
        let models = ids.map { $0.lowercased() }
        let hasUnknown = models.contains { !$0.hasPrefix("gemini") && !Family.thirdParty.matches($0) }
        let missing: AntigravityModelAvailability = hasUnknown ? .unknown : .unavailable
        return (
            models.contains(where: Family.thirdParty.matches) ? .available : missing,
            models.contains(where: Family.argon.matches) ? .available : missing
        )
    }

    private static func cliModelIDs(_ data: Data) -> [String]? {
        guard let list = String(data: data, encoding: .utf8) else { return nil }
        if list.first(where: { !$0.isWhitespace }) == "{" {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let report = try? decoder.decode(CLIModelList.self, from: data),
                report.status == "SUCCESS", report.numTurns == 0, report.command.name == "models"
            else { return nil }
            return report.command.data.models.map(\.id)
        }

        // Keep accepting the older tab-separated listing when it is returned.
        let rows = list.split(whereSeparator: \.isNewline)
        let models = rows.compactMap { row -> String? in
            let columns = row.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard columns.count == 2, !columns[1].isEmpty else { return nil }
            return String(columns[0])
        }
        return models.count == rows.count ? models : nil
    }

    private struct CLIModelList: Decodable {
        let status: String
        let numTurns: Int
        let command: Command

        struct Command: Decodable {
            let name: String
            let data: ModelData
        }

        struct ModelData: Decodable {
            let models: [Model]
        }

        struct Model: Decodable {
            let id: String
        }
    }

    private enum Family {
        case thirdParty, argon

        func matches(_ identifier: String) -> Bool {
            switch self {
            case .thirdParty: identifier.hasPrefix("claude") || identifier.hasPrefix("gpt")
            case .argon: identifier.hasPrefix("gemini") && identifier.contains("argon")
            }
        }
    }
}
