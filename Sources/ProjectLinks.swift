import AppKit

enum ProjectLinks {
    static let repository = URL(string: "https://github.com/darxfame/read.md-notepad")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/darxfame/read.md-notepad/releases/latest")!

    struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        struct Asset: Decodable { let name: String }

        var page: URL { ProjectLinks.repository.appending(path: "releases/tag").appending(path: tag_name) }
    }

    private struct Version: Comparable {
        let parts: [Int]

        init?(_ value: String) {
            let raw = value.hasPrefix("v") ? value.dropFirst() : value[...]
            let segments = raw.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = segments.compactMap { Int($0) }
            guard segments.count == 3, numbers.count == 3,
                  segments.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
            parts = numbers
        }

        static func < (left: Version, right: Version) -> Bool {
            left.parts.lexicographicallyPrecedes(right.parts)
        }
    }

    static func availableRelease(_ release: Release, installed: String) -> Bool {
        guard !release.draft, !release.prerelease,
              let current = Version(installed), let remote = Version(release.tag_name), current < remote else { return false }
        #if arch(arm64)
        let asset = "Markfern-macOS-arm64.zip"
        #else
        let asset = "Markfern-macOS-x86_64.zip"
        #endif
        return release.assets.contains { $0.name == asset }
    }

    static func latestRelease() async throws -> Release? {
        var request = URLRequest(url: latestAPI, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Markfern", forHTTPHeaderField: "User-Agent")
        let (data, reply) = try await URLSession.shared.data(for: request)
        guard let response = reply as? HTTPURLResponse, response.url?.scheme == "https",
              response.url?.host == "api.github.com" else { throw URLError(.badServerResponse) }
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Release.self, from: data)
    }
}
