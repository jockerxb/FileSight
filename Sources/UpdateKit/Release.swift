import Foundation

// No request parameters. Search text, local version, paths and bookmarks never cross this interface.
@objc(FileSightReleaseChecking)
public protocol ReleaseChecking {
    func latestRelease(withReply reply: @escaping (String?) -> Void)
}

public struct Release {
    public let tag: String
    private let numbers: [Int]
    public var version: String { String(tag.dropFirst()) }
    public var downloadURL: URL {
        URL(string: "https://github.com/jockerxb/FileSight/releases/download/\(tag)/FileSight.zip")!
    }

    // FileSight uses both v2.3 and v2.3.2, including when GitHub marks a release as a preview.
    public init?(tag: String) {
        guard tag.first == "v", tag.utf8.count < 40 else { return nil }
        let parts = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let values = parts.compactMap { Int($0) }
        guard values.count == parts.count else { return nil }
        self.numbers = values.count == 2 ? values + [0] : values
        self.tag = tag
    }

    public func isNewer(than other: Release) -> Bool {
        other.numbers.lexicographicallyPrecedes(numbers)
    }

    public static func latest(from data: Data) throws -> Release? {
        struct Entry: Decodable {
            struct Asset: Decodable {
                let name, state, browser_download_url: String
                let size: Int
            }
            let tag_name: String
            let draft: Bool
            let assets: [Asset]
        }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        let candidates = entries.compactMap { entry -> (Release, Entry)? in
            guard !entry.draft, let release = Release(tag: entry.tag_name) else { return nil }
            return (release, entry)
        }
        guard let (latest, entry) = candidates.max(by: { $1.0.isNewer(than: $0.0) }),
              entry.assets.contains(where: {
                  $0.name == "FileSight.zip" && $0.state == "uploaded" && $0.size > 0 &&
                  $0.browser_download_url == latest.downloadURL.absoluteString
              }) else { return nil }
        return latest
    }
}
