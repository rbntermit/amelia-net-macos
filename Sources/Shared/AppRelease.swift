import Foundation

// Local previews can check channel availability. Only signed Sparkle may offer an install.
enum AppRelease {
    static let base = "https://sub.ameliajustamelia.com:9443/app/macos/"
    static func index(vpn: Bool) -> URL {
        URL(string: base + (vpn ? "appcast-vpn.xml" : "appcast.xml"))!
    }

    static func validate(_ data: Data, vpn: Bool) throws {
        guard data.count <= 524288, let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw AmeliaError.request }
        let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        let entries = try doc.nodes(forXPath: "/rss/channel/item/enclosure")
        guard !entries.isEmpty else { throw AmeliaError.request }
        for item in entries {
            guard let element = item as? XMLElement, let url = element.attribute(forName: "url")?.stringValue,
                  url.hasPrefix(base), let length = Int(element.attribute(forName: "length")?.stringValue ?? ""), length > 0,
                  let signature = element.attributes?.first(where: { $0.localName == "edSignature" })?.stringValue,
                  Data(base64Encoded: signature)?.count == 64 else { throw AmeliaError.request }
            let name = String(url.dropFirst(base.count))
            let pattern = #"^Amelia[.]Net-[0-9]+[.][0-9]+[.][0-9]+-macOS-universal"# + (vpn ? "-vpn" : "") + #"[.]dmg\z"#
            guard name.range(of: pattern, options: .regularExpression) != nil else { throw AmeliaError.request }
        }
    }
}
