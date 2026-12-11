import Foundation

struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let downloadURL: URL

        private enum CodingKeys: String, CodingKey {
            case name
            case downloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let htmlURL: URL
    let name: String?
    let assets: [Asset]

    var version: String {
        tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// The one-click updater's download target — the same
    /// Butterfly-*.zip asset scripts/install.sh looks for.
    var appDownloadURL: URL? {
        assets.first { $0.name.hasPrefix("Butterfly-") && $0.name.hasSuffix(".zip") }?.downloadURL
    }

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case name
        case assets
    }
}

/// Checks GitHub Releases only. No analytics or user data is sent.
final class UpdateChecker {
    private let repository = "gajeradhrumil38/lil-butterfly-mac"
    private let currentVersion: String

    init(currentVersion: String) {
        self.currentVersion = currentVersion
    }

    func check(completion: @escaping (Result<GitHubRelease?, Error>) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            completion(.failure(UpdateError.invalidURL))
            return
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Butterfly/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [currentVersion] data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(UpdateError.invalidResponse))
                return
            }
            guard (200..<300).contains(http.statusCode), let data else {
                completion(.failure(UpdateError.httpStatus(http.statusCode)))
                return
            }
            do {
                let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
                completion(Self.isNewer(release.version, than: currentVersion) ? .success(release) : .success(nil))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    /// "1.2" for 1.2.7. A change here is a main update and earns a card; a
    /// change in the last number only gets the menu bar dot.
    static func series(of version: String) -> String {
        let parts = versionParts(version)
        return "\(parts.first ?? 0).\(parts.count > 1 ? parts[1] : 0)"
    }

    static func isMainUpdate(_ remote: String, from local: String) -> Bool {
        isNewer(series(of: remote), than: series(of: local))
    }

    static func isNewer(_ remote: String, than local: String) -> Bool {
        let remoteParts = versionParts(remote)
        let localParts = versionParts(local)
        let count = max(remoteParts.count, localParts.count)
        for index in 0..<count {
            let remotePart = index < remoteParts.count ? remoteParts[index] : 0
            let localPart = index < localParts.count ? localParts[index] : 0
            if remotePart != localPart { return remotePart > localPart }
        }
        return false
    }

    private static func versionParts(_ version: String) -> [Int] {
        version
            .split(separator: ".")
            .map { component in
                Int(component.filter { $0.isNumber }) ?? 0
            }
    }

    enum UpdateError: LocalizedError {
        case invalidURL
        case invalidResponse
        case httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "The update URL is invalid."
            case .invalidResponse: return "GitHub returned an invalid update response."
            case .httpStatus(let code): return "GitHub returned HTTP \(code)."
            }
        }
    }
}
