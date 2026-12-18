import Foundation

public enum PluginRender {
    public static let name = Notification.Name("com.jshriver.beatkey.rendered")
    public static let proto = 1

    public static func userInfo(suffix: String) -> [String: Any] { ["proto": proto, "suffix": suffix] }

    public static func decode(_ info: [AnyHashable: Any]?) -> (suffix: String?, refusal: String?) {
        guard let info else { return (nil, "no payload") }
        guard (info["proto"] as? NSNumber)?.intValue == proto else {
            return (nil, "protocol \(info["proto"] ?? "none") is unknown; update the plug-in and the app together")
        }
        guard let suffix = info["suffix"] as? String, !suffix.isEmpty, suffix.count <= 32 else { return (nil, "no clip name ending") }
        return (suffix, nil)
    }
}
