import Foundation

struct HomePath: Codable, Equatable, Hashable, Sendable {
    static let home = HomePath(components: [])

    let components: [String]

    var displayValue: String {
        components.isEmpty ? "~" : "~/" + components.joined(separator: "/")
    }

    var unixValue: String {
        components.isEmpty ? "/home/workspace" : "/home/workspace/" + components.joined(separator: "/")
    }

    init(components: [String]) {
        self.components = components
    }

    init(_ rawValue: String) throws {
        let normalized: String
        if rawValue == "~" || rawValue.hasPrefix("~/") {
            normalized = String(rawValue.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if rawValue == "/home/workspace" || rawValue.hasPrefix("/home/workspace/") {
            normalized = String(rawValue.dropFirst("/home/workspace".count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if rawValue.hasPrefix("/") {
            throw HomePathError.outsideHome
        } else {
            normalized = rawValue
        }

        var components: [String] = []
        for component in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                guard !components.isEmpty else { throw HomePathError.outsideHome }
                components.removeLast()
            default:
                guard !component.contains("\\") else { throw HomePathError.invalidComponent }
                components.append(String(component))
            }
        }
        self.components = components
    }
}

/// An absolute path in the guest filesystem.
///
/// `HomePath` intentionally cannot escape the user workspace. The shell's
/// current directory is broader than that boundary (`/tmp` and `/etc` are
/// valid Unix locations), so runtime state uses `GuestPath` instead and only
/// converts back to `HomePath` when a path is inside the shared Home.
struct GuestPath: Codable, Equatable, Hashable, Sendable {
    static let home = GuestPath(homePath: .home)

    private static let homeComponents = ["home", "workspace"]

    let components: [String]

    var unixValue: String {
        components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    var displayValue: String {
        if components == Self.homeComponents {
            return "~"
        }
        if components.starts(with: Self.homeComponents) {
            let suffix = components.dropFirst(Self.homeComponents.count)
            return suffix.isEmpty ? "~" : "~/" + suffix.joined(separator: "/")
        }
        return unixValue
    }

    var homePath: HomePath? {
        guard components.starts(with: Self.homeComponents) else { return nil }
        return HomePath(components: Array(components.dropFirst(Self.homeComponents.count)))
    }

    init(homePath: HomePath) {
        components = Self.homeComponents + homePath.components
    }

    init(_ rawValue: String) throws {
        if rawValue == "~" || rawValue.hasPrefix("~/") {
            components = try Self.normalize(
                String(rawValue.dropFirst()),
                startingWith: Self.homeComponents
            )
            return
        }

        guard rawValue.hasPrefix("/") else {
            throw GuestPathError.relativePath
        }
        components = try Self.normalize(rawValue, startingWith: [])
    }

    private static func normalize(
        _ rawValue: String,
        startingWith prefix: [String]
    ) throws -> [String] {
        var normalized = prefix
        let path = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                if !normalized.isEmpty {
                    normalized.removeLast()
                }
            default:
                guard !component.contains("\0") else {
                    throw GuestPathError.invalidComponent
                }
                normalized.append(String(component))
            }
        }
        return normalized
    }

    private enum CodingKeys: String, CodingKey {
        case unixValue
        case components
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let unixValue = try container.decodeIfPresent(String.self, forKey: .unixValue) {
            try self.init(unixValue)
            return
        }

        // Older Session.json files stored HomePath's relative components.
        if let components = try container.decodeIfPresent([String].self, forKey: .components) {
            self.init(homePath: HomePath(components: components))
            return
        }

        throw DecodingError.dataCorruptedError(
            forKey: .unixValue,
            in: container,
            debugDescription: "GuestPath requires an absolute Unix path"
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(unixValue, forKey: .unixValue)
    }
}

enum HomePathError: Error, Equatable {
    case outsideHome
    case invalidComponent
}

enum GuestPathError: Error, Equatable {
    case relativePath
    case invalidComponent
}
