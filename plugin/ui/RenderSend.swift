import AppKit

@_cdecl("bkp_face_rendered")
public func bkp_face_rendered(_ suffix: UnsafePointer<CChar>?) -> Int32 {
    RenderSend.post(suffix.map { String(cString: $0) } ?? "").rawValue
}

enum RenderSend {
    enum Outcome: Int32 { case posted = 0, appClosed = 1, sandboxed = 2, noSuffix = 3 }

    static func post(_ suffix: String, env: AppHandoff.Env = .live) -> Outcome {
        guard !suffix.isEmpty else { return .noSuffix }
        guard !env.sandboxed() else { return .sandboxed }
        guard env.appRunning() else { return .appClosed }
        env.post(PluginRender.name, PluginRender.userInfo(suffix: suffix))
        return .posted
    }
}
