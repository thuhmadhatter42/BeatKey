import AppKit
import SwiftUI

enum RecentsMenu {
    static let showTitle = "Show Reading"
    static let copyTitle = "Copy Link"
    static let openTitle = "Open Link"
    static let saveTitle = "Save Links to Downloads"
    static let clearTitle = "Clear Menu"
    static let linkLength = 60

    static func entries(_ recents: RecentStore, busy: Bool, show: @escaping (Reading) -> Void,
                        copy: @escaping (String) -> Void = RecentsMenu.copy,
                        open: @escaping (String) -> Void = RecentsMenu.open) -> [PopupMenu.Item] {
        recents.readings.map { r in
            var shown = PopupMenu.Item(title: r.title) { show(r) }
            shown.enabled = !busy
            guard let link = r.link else { return shown }
            shown.title = showTitle
            var address = PopupMenu.Item(title: short(link)) {}
            address.enabled = false
            return PopupMenu.Item(title: r.title, submenu: [
                shown,
                PopupMenu.Item(title: copyTitle) { copy(link) },
                PopupMenu.Item(title: openTitle) { open(link) },
                .separator,
                address,
            ])
        }
    }

    static func popup(_ recents: RecentStore, busy: Bool, show: @escaping (Reading) -> Void,
                      save: @escaping () -> Void) -> [PopupMenu.Item] {
        var saving = PopupMenu.Item(title: saveTitle, action: save)
        saving.enabled = !recents.links.isEmpty
        return entries(recents, busy: busy, show: show)
            + [.separator, saving, PopupMenu.Item(title: clearTitle) { recents.clear() }]
    }

    static func webURL(_ link: String) -> URL? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = URL(string: text.contains(":") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    static func copy(_ link: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        AppLog.log("recent readings: link copied")
    }

    static func open(_ link: String) {
        guard let url = webURL(link), NSWorkspace.shared.open(url) else {
            AppLog.log("recent readings: link could not be opened")
            NSSound.beep()
            return
        }
        AppLog.log("recent readings: link opened")
    }

    static func saveLinks(_ recents: RecentStore) {
        NSApp.activate(ignoringOtherApps: true)
        do {
            let file = try LinksLog.save(recents.links, to: Doctor.downloadsFolder(env: ProcessInfo.processInfo.environment))
            AppLog.log("saved \(recents.links.count) link(s) to \(file.path)")
            let alert = NSAlert()
            alert.messageText = "Saved to Downloads"
            alert.informativeText = file.lastPathComponent
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        } catch {
            AppLog.log("could not save the links file: \(error)")
            NSAlert(error: error).runModal()
        }
    }

    private static func short(_ link: String) -> String {
        link.count <= linkLength ? link : link.prefix(linkLength - 1) + "…"
    }
}

struct PopupMenuItems: View {
    let items: [PopupMenu.Item]

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if let sub = item.submenu {
                Menu(item.title) { AnyView(PopupMenuItems(items: sub)) }
            } else if let action = item.action {
                Button(item.title, action: action).disabled(!item.enabled)
            } else {
                Divider()
            }
        }
    }
}
