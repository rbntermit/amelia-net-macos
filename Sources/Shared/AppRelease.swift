import Foundation

struct AppRelease: Decodable, Equatable, Sendable {
    private struct Asset: Decodable, Equatable, Sendable {
        let name: String
        let state: String
    }

    static let index = URL(string: "https://api.github.com/repos/rbntermit/amelia-net-macos/releases?per_page=20")!
    private let tag: String
    private let draft: Bool
    private let assets: [Asset]

    private enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
        case draft, assets
    }

    var version: String { String(tag.dropFirst()) }
    var page: URL { URL(string: "https://github.com/rbntermit/amelia-net-macos/releases/tag/" + tag)! }

    static func latest(in data: Data, current: String, vpn: Bool) throws -> AppRelease? {
        guard let installed = components(current) else { throw AmeliaError.request }
        let eligible = try JSONDecoder().decode([AppRelease].self, from: data).compactMap { release
            -> (release: AppRelease, version: [Int])? in
            guard !release.draft, release.tag.hasPrefix("v"), let version = components(release.version),
                  installed.lexicographicallyPrecedes(version) else { return nil }
            let suffix = vpn ? "-vpn" : ""
            let asset = "Amelia.Net-\(release.version)-macOS-universal\(suffix).dmg"
            guard release.assets.contains(where: { $0.name == asset && $0.state == "uploaded" }) else { return nil }
            return (release, version)
        }
        return eligible.max { $0.version.lexicographicallyPrecedes($1.version) }?.release
    }

    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            (1...9).contains(part.utf8.count) && part.utf8.allSatisfy { (48...57).contains($0) }
                && (part.utf8.count == 1 || part.first != "0")
        }) else { return nil }
        return parts.compactMap { Int($0) }
    }
}
