import SwiftUI

struct KeyPlayerGroup: View {
    @ObservedObject var settings: KeySoundSettings
    let catalog: InstrumentCatalog
    var pick: (KeySound) -> Void = KeyPlayerGroup.choose
    var edit: () -> Void = { InstrumentEditor.shared.open() }
    @State private var makers: [InstrumentMaker] = []
    @Environment(\.palette) private var palette

    static func choose(_ sound: KeySound) {
        InstrumentEditor.shared.close()
        KeySoundSettings.shared.set(sound, from: "Settings")
        NoteSynth.shared.prepare()
    }

    var body: some View {
        SettingsGroup("Key player") {
            SettingsRow("Sound") {
                HStack(spacing: Theme.S.m) {
                    SettingsMenu(current: settings.problem?.rowValue ?? settings.sound.title,
                                 alarm: settings.problem?.silent == true) { items }
                    if settings.sound.instrument != nil, settings.problem?.silent != true {
                        SettingsButton("Edit sound…", action: edit)
                            .accessibility(hint: Text("Opens the instrument's own window to pick its sound"))
                    }
                }
            }
            .helpTip(HelpText.settingsKeySound)
            if let p = settings.problem {
                HStack(spacing: Theme.S.s) {
                    Text(p.message).font(Theme.T.note).foregroundColor(p.silent ? Theme.redText : palette.a2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.S.m).padding(.vertical, Theme.S.s)
            }
        }
        .onAppear { makers = catalog.byMaker() }
    }

    @ViewBuilder private var items: some View {
        ForEach(KeySound.builtIn, id: \.self) { s in item(s.title, s) }
        if !makers.isEmpty {
            Divider()
            Section(header: Text("Instruments")) {
                ForEach(makers) { m in
                    Menu(m.maker) {
                        ForEach(m.instruments, id: \.id) { i in item(i.name, .instrument(i)) }
                    }
                }
            }
        }
    }

    private func item(_ title: String, _ sound: KeySound) -> some View {
        Toggle(title, isOn: Binding(get: { settings.sound.id == sound.id }, set: { _ in pick(sound) }))
    }
}
