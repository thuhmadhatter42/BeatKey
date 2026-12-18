import Foundation

final class PluginRenderListener {
    static let shared = PluginRenderListener()

    private let transport: PluginSendListener.Transport
    private let rename: (String) -> String
    private let queue = DispatchQueue(label: "com.jshriver.beatkey.render-rename", qos: .utility)
    private var installed = false

    init(transport: PluginSendListener.Transport = .distributed,
         rename: @escaping (String) -> String = { PTSLRenderName.run(suffix: $0) }) {
        self.transport = transport
        self.rename = rename
    }

    func install() {
        guard !installed else { return }
        installed = true
        transport.observe(PluginRender.name) { [weak self] info in self?.handle(info) }
    }

    func handle(_ info: [AnyHashable: Any]?, done: (() -> Void)? = nil) {
        let d = PluginRender.decode(info)
        guard let suffix = d.suffix else {
            AppLog.log("ERROR plug-in render refused: \(d.refusal ?? "unreadable")")
            done?()
            return
        }
        AppLog.log("plug-in rendered a clip ending \"\(suffix)\": renaming its file in Pro Tools")
        queue.async { [rename] in
            AppLog.log(rename(suffix))
            done?()
        }
    }
}
