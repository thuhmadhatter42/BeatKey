import AppKit

enum ToolsPrompt {
    static let title = "Download from links?"
    static let getIt = "Get It"
    static let notNow = "Not Now"
    static let ownership = "Only download audio you own or have permission to use."

    static func text(_ missing: [DownloadTool]) -> String {
        let what: String
        switch Set(missing) {
        case [.deno]:
            what = "\(Brand.name) now needs the free Deno runtime that yt-dlp runs on to download from links. Get it from its GitHub page?"
        case [.ytdlp, .deno]:
            what = "\(Brand.name) uses the free yt-dlp tool, and the Deno runtime it runs on, to download from links. Get them from their GitHub pages?"
        default:
            what = "\(Brand.name) uses the free yt-dlp tool to download from links. Get it from its GitHub page?"
        }
        return what + " " + ownership
    }

    static func ask(_ missing: [DownloadTool]) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text(missing)
        a.addButton(withTitle: getIt)
        a.addButton(withTitle: notNow).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}
