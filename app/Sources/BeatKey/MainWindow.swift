import SwiftUI

struct MainWindow<Content: View>: Scene {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some Scene {
        WindowGroup { content() }
            .windowStyle(HiddenTitleBarWindowStyle())
            .handlesExternalEvents(matching: [])
            .sizedToContent()
    }
}

private extension Scene {
    func sizedToContent() -> some Scene {
        if #available(macOS 13.0, *) {
            return windowResizability(.contentSize)
        }
        return self
    }
}
