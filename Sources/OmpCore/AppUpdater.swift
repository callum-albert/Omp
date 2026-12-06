import Foundation

/// A dot-separated numeric version. GitHub tags such as `v0.3.5` and prerelease
/// suffixes such as `v0.3.5-beta.1` are reduced to their numeric components so
/// ordering never depends on tag decoration.
public struct SemanticVersion: Comparable, Sendable, Equatable {
    public let components: [Int]

    public init?(_ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        if let separator = value.firstIndex(of: "-") { value = String(value[..<separator]) }
        if let separator = value.firstIndex(of: "+") { value = String(value[..<separator]) }
        guard !value.isEmpty else { return nil }
        var components: [Int] = []
        for part in value.split(separator: ".", omittingEmptySubsequences: false) {
            guard !part.isEmpty,
                  part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let number = Int(part)
            else { return nil }
            components.append(number)
        }
        self.components = components
    }

    public static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let lhsValue = index < lhs.components.count ? lhs.components[index] : 0
            let rhsValue = index < rhs.components.count ? rhs.components[index] : 0
            if lhsValue != rhsValue { return false }
        }
        return true
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let lhsValue = index < lhs.components.count ? lhs.components[index] : 0
            let rhsValue = index < rhs.components.count ? rhs.components[index] : 0
            if lhsValue != rhsValue { return lhsValue < rhsValue }
        }
        return false
    }
}

public struct GitHubReleaseAsset: Sendable, Equatable {
    public let name: String
    public let downloadURL: URL
    public let size: Int

    public init(name: String, downloadURL: URL, size: Int) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
    }
}

public struct GitHubRelease: Sendable, Equatable {
    public let tagName: String
    public let version: SemanticVersion
    public let name: String
    public let body: String
    public let htmlURL: URL
    public let assets: [GitHubReleaseAsset]

    public init(tagName: String, version: SemanticVersion, name: String, body: String, htmlURL: URL, assets: [GitHubReleaseAsset]) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.assets = assets
    }
}

public enum UpdateFeed {
    public static func parseLatestRelease(data: Data) throws -> GitHubRelease {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw OmpError("发布信息不是有效的 JSON。")
        }
        guard let json = object as? [String: Any] else {
            throw OmpError("发布信息格式无效。")
        }
        guard let tagName = (json["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tagName.isEmpty
        else { throw OmpError("发布信息缺少版本标签。") }
        guard let version = SemanticVersion(tagName) else {
            throw OmpError("无法解析版本号：\(tagName)")
        }
        guard let htmlString = json["html_url"] as? String,
              !htmlString.isEmpty,
              let htmlURL = URL(string: htmlString)
        else { throw OmpError("发布信息缺少页面链接。") }

        let rawName = (json["name"] as? String) ?? ""
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? tagName : rawName
        let body = (json["body"] as? String) ?? ""
        let assets = (json["assets"] as? [Any] ?? []).compactMap { item -> GitHubReleaseAsset? in
            guard let item = item as? [String: Any],
                  let name = item["name"] as? String, !name.isEmpty,
                  let download = item["browser_download_url"] as? String,
                  !download.isEmpty,
                  let url = URL(string: download)
            else { return nil }
            let size = (item["size"] as? NSNumber)?.intValue ?? 0
            return GitHubReleaseAsset(name: name, downloadURL: url, size: size)
        }
        return GitHubRelease(tagName: tagName, version: version, name: name, body: body, htmlURL: htmlURL, assets: assets)
    }

    public static func preferredAsset(from release: GitHubRelease) -> GitHubReleaseAsset? {
        func preferred(_ assets: [GitHubReleaseAsset]) -> GitHubReleaseAsset? {
            assets.first { asset in
                let name = asset.name.lowercased()
                return name.contains("arm64") || name.contains("macos")
            } ?? assets.first
        }
        let diskImages = release.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        if let asset = preferred(diskImages) { return asset }
        return preferred(release.assets.filter { $0.name.lowercased().hasSuffix(".zip") })
    }

    public static func isUpdateAvailable(currentVersion: String, latest: GitHubRelease) -> Bool {
        guard let current = SemanticVersion(currentVersion) else { return true }
        return latest.version > current
    }
}
