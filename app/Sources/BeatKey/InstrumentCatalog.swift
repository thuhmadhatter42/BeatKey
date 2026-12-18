import AVFoundation

struct InstrumentMaker: Identifiable, Equatable {
    let maker: String
    var instruments: [AUInstrument]
    var id: String { maker }
}

struct InstrumentCatalog {
    let installed: () -> [AUInstrument]

    static let system = InstrumentCatalog {
        let any = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice, componentSubType: 0,
                                            componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: any).map { c in
            let d = c.audioComponentDescription
            return AUInstrument(type: d.componentType, subType: d.componentSubType, manufacturer: d.componentManufacturer,
                                name: c.name, maker: c.manufacturerName)
        }
    }

    func list() -> [AUInstrument] {
        installed().sorted {
            let m = $0.maker.localizedStandardCompare($1.maker)
            return m == .orderedSame ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : m == .orderedAscending
        }
    }

    func byMaker() -> [InstrumentMaker] {
        list().reduce(into: []) { groups, i in
            if groups.last?.maker == i.maker { groups[groups.count - 1].instruments.append(i) }
            else { groups.append(InstrumentMaker(maker: i.maker, instruments: [i])) }
        }
    }

    func isInstalled(_ i: AUInstrument) -> Bool { installed().contains { $0.id == i.id } }
}
