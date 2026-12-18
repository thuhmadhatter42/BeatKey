import SwiftUI

struct FaceStatus: Equatable {
    enum Kind: Equatable { case info, ok, error }
    var text: String
    var kind: Kind = .info
    var detail: String? = nil
}

struct DownloadMenu: Equatable {
    var history: [DownloadPlacement] = []
    var placements: [DownloadPlacement] = DownloadPlacement.all
    var canImport = true

    static let title = "PUT IT IN PRO TOOLS"
    static let saveOnly = "SAVE ONLY · SHOW IN FINDER"
    static let width: CGFloat = 248
    static let rowHeight: CGFloat = 22
}

struct StatusLine: View {
    @Environment(\.palette) private var palette
    let status: FaceStatus

    var body: some View {
        Text(status.text.uppercased())
            .captionStyle()
            .foregroundColor(status.kind == .error ? Theme.redText : status.kind == .ok ? palette.a1 : palette.a2)
            .multilineTextAlignment(.center)
            .lineLimit(2).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .nativeHelp(status.detail ?? status.text)
            .accessibilityElement(children: .ignore)
            .accessibility(label: Text(status.text))
    }
}

struct SessionField: View {
    @Environment(\.palette) private var palette
    let tempo: String?

    var body: some View {
        HStack(spacing: 0) {
            Text("SESSION \(tempo ?? "—")").labelStyle().foregroundColor(palette.a2)
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.S.m)
        .recessedField()
        .helpBlocker()
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(tempo.map { "Session tempo \($0)" } ?? "No session tempo"))
    }
}

struct DownloadMenuPanel: View {
    @Environment(\.palette) private var palette
    let menu: DownloadMenu
    let pick: (DownloadPlacement?) -> Void
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(menu.canImport ? DownloadMenu.title : "DOWNLOAD").captionStyle().foregroundColor(palette.a2)
                Spacer(minLength: 0)
                Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundColor(palette.a2) }
                    .buttonStyle(PlainButtonStyle())
                    .accessibility(label: Text("Close the download menu"))
            }
            .frame(height: DownloadMenu.rowHeight)
            if menu.canImport {
                if !menu.history.isEmpty {
                    section("RECENT")
                    ForEach(menu.history, id: \.wire) { p in row(p.label.uppercased(), dim: true) { pick(p) } }
                    rule
                }
                ForEach(menu.placements, id: \.wire) { p in row(p.label.uppercased()) { pick(p) } }
                rule
            }
            row(DownloadMenu.saveOnly) { pick(nil) }
        }
        .padding(.horizontal, Theme.S.m)
        .padding(.vertical, Theme.S.xs)
        .frame(width: DownloadMenu.width)
        .lcdGlass(radius: Theme.R.well)
        .background(shape.fill(Color.black).shadow(color: Color.black.opacity(0.6), radius: 8, y: 4))
        .accessibilityElement(children: .contain)
        .accessibility(label: Text("Where the download goes"))
    }

    private func section(_ t: String) -> some View {
        Text(t).captionStyle().foregroundColor(palette.a3).frame(height: 16)
    }

    private var rule: some View {
        Rectangle().fill(palette.a4).frame(height: 1).padding(.vertical, 3)
    }

    private func row(_ title: String, dim: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(Theme.T.body).foregroundColor(dim ? palette.a2 : palette.a1).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: DownloadMenu.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .pointingHand()
    }
}
