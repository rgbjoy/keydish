#if KEYDISH_UPDATE_TESTS
import Foundation

@main
enum UpdateTests {
    static func endpoint(_ path: String, origin: String, access: UpdateEndpoint.Access) throws -> UpdateEndpoint {
        struct Settings: Decodable {
            let SUFeedURL, SUPublicEDKey, KeydishUpdateAccess: String
            let SUVerifyUpdateBeforeExtraction, SURequireSignedFeed, SURequireFeedBundleIdentifier: Bool
            let SUSendProfileInfo, SUAutomaticallyUpdate: Bool
            let SUEnableAutomaticChecks: Bool?
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let settings = try PropertyListDecoder().decode(Settings.self, from: data)
        precondition(settings.SUFeedURL == origin + "/appcast.xml")
        precondition(settings.KeydishUpdateAccess == access.rawValue)
        precondition(settings.SUPublicEDKey == "blFd8/BBMY0eo2OeJE3xbjFkKzI4wVgfrOiEsUwjnms=")
        precondition(settings.SUVerifyUpdateBeforeExtraction && settings.SURequireSignedFeed)
        precondition(settings.SURequireFeedBundleIdentifier && !settings.SUSendProfileInfo)
        precondition(!settings.SUAutomaticallyUpdate && settings.SUEnableAutomaticChecks == nil)
        let endpoint = UpdateEndpoint(feed: settings.SUFeedURL, access: settings.KeydishUpdateAccess)!
        precondition(endpoint.origin == origin && endpoint.access == access)
        return endpoint
    }

    static func main() throws {
        let buyers = try endpoint(CommandLine.arguments[1], origin: "https://keydish.app", access: .buyers)
        let free = try endpoint(CommandLine.arguments[2], origin: "https://updates.example.org", access: .public)
        let feed = buyers.origin + "/appcast.xml"
        for invalid in ["http://keydish.app/appcast.xml", "https://user@keydish.app/appcast.xml",
                        "https://keydish.app:443/appcast.xml", "https://localhost/appcast.xml",
                        "https://-keydish.app/appcast.xml", buyers.origin + "/other.xml",
                        feed + "?next=1", feed + "#fragment", feed + "/"] {
            precondition(UpdateEndpoint(feed: invalid, access: "buyers") == nil, invalid)
        }
        precondition(UpdateEndpoint(feed: feed, access: "private") == nil)

        let version = "4.2.0"
        let path = "/api/download?version=" + version
        let download = buyers.origin + path
        let body = String(repeating: "Az9_-", count: 8) + "xyz"
        let fixture = "kd1_" + body
        precondition(UpdateEndpoint.isCode(fixture))

        // Count reads independently of headers. Even a read with no outbound
        // header would unnecessarily touch the buyer's Keychain.
        func check(_ endpoint: UpdateEndpoint, _ address: String, method: String = "GET",
                   itemVersion: String = version, code: String? = fixture,
                   reads: Int = 0, authorized: Bool = false) {
            let request = NSMutableURLRequest(url: URL(string: address)!)
            request.httpMethod = method
            var count = 0
            endpoint.authorize(request, version: itemVersion) { count += 1; return code }
            precondition(count == reads, address)
            precondition(request.url?.absoluteString == address)
            let header = request.value(forHTTPHeaderField: "Authorization")
            precondition(header == (authorized ? "Bearer " + fixture : nil), address)
            precondition(request.cachePolicy == (authorized ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy))
        }

        precondition(buyers.allows(URL(string: download), version: version))
        check(buyers, download, reads: 1, authorized: true)
        precondition(free.allows(URL(string: free.origin + path), version: version))
        check(free, free.origin + path)
        check(buyers, download, method: "POST")
        check(buyers, download, method: "HEAD")
        precondition(!buyers.allows(nil, version: version))
        for invalid in [feed, "http://keydish.app" + path, free.origin + path,
                        "https://keydish.app.example.org" + path, "https://keydish.app@example.org" + path,
                        "https://keydish.app:443" + path, buyers.origin + "/other" + path,
                        buyers.origin + "/api/%64ownload?version=" + version, download + "#fragment",
                        download + "&version=" + version, download + "&next=1", download + "1"] {
            precondition(!buyers.allows(URL(string: invalid), version: version), invalid)
            check(buyers, invalid)
        }
        for invalid in ["", "4.2", "v4.2.0", "4.2.0-beta", "4.2.0&next=1"] {
            let address = buyers.origin + "/api/download?version=" + invalid
            precondition(!buyers.allows(URL(string: address), version: invalid))
            check(buyers, address, itemVersion: invalid)
        }
        check(buyers, download, code: nil, reads: 1)
        for invalid in ["", "kd2_" + body, String(fixture.dropLast()), fixture + "X",
                        fixture + "\n", "kd1_+" + body.dropFirst(), "kd1_/" + body.dropFirst()] {
            precondition(!UpdateEndpoint.isCode(invalid))
            check(buyers, download, code: invalid, reads: 1)
        }
        print("Update configuration and download policy passed")
    }
}
#endif
