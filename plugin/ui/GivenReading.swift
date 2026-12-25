import Foundation

extension PluginReading {
    func give(to token: UInt64, how: String) -> Bool {
        guard var r = cReading else { return false }
        return name.withCString { n in how.withCString { h in bkp_view_set_reading(token, &r, n, h) } } == 0
    }

    private var cReading: bk_reading? {
        let toneless = keys.isEmpty && percents.isEmpty
        let names = toneless ? ["C", "Am", "G"] : keys, shares = toneless ? [0, 0, 0] : percents
        guard names.count >= 3, shares.count >= 3 else { return nil }
        func key(_ i: Int) -> bk_key? {
            let index = names[i].withCString { bk_key_index($0) }
            guard let name = bk_key_name(index) else { return nil }
            var k = bk_key()
            withUnsafeMutableBytes(of: &k.name) { out in
                for (j, b) in String(cString: name).utf8.prefix(out.count - 1).enumerated() { out[j] = b }
            }
            k.percent = shares[i]
            return k
        }
        guard let a = key(0), let b = key(1), let c = key(2) else { return nil }
        var r = bk_reading()
        r.keys = (a, b, c)
        r.has_bpm = 1
        r.bpm = bpm
        if let x = bpmExact { r.has_bpm_exact = 1; r.bpm_exact = x }
        if let t = tuningCents { r.has_tuning = 1; r.tuning_cents = t }
        if let notes = chroma, notes.count == 12 {
            withUnsafeMutableBytes(of: &r.chroma) { out in
                let slots = out.bindMemory(to: Double.self)
                for i in 0..<12 { slots[i] = notes[i] }
            }
        }
        return r
    }
}
