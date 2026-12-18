import AVFoundation
import CoreAudio

enum PCM {
    static func mono(_ channels: [UnsafeBufferPointer<Float>], channel: Int) -> [Float] {
        guard let first = channels.first else { return [] }
        if channel >= 1 && channel <= channels.count { return Array(channels[channel - 1]) }
        if channels.count == 1 { return Array(first) }
        let n = channels.map(\.count).min() ?? 0
        var out = [Float](repeating: 0, count: n)
        let scale = 1 / Float(channels.count)
        for c in channels { for i in 0..<n { out[i] += c[i] * scale } }
        return out
    }

    static func mono(_ buffer: AVAudioPCMBuffer, channel: Int) -> [Float] {
        guard let data = buffer.floatChannelData else { return [] }
        let frames = Int(buffer.frameLength)
        let fmt = buffer.format
        if fmt.isInterleaved {
            let ch = Int(fmt.channelCount)
            let all = UnsafeBufferPointer(start: data[0], count: frames * ch)
            if channel >= 1 && channel <= ch { return stride(from: channel - 1, to: all.count, by: ch).map { all[$0] } }
            return (0..<frames).map { f in (0..<ch).reduce(Float(0)) { $0 + all[f * ch + $1] } / Float(ch) }
        }
        let chans = (0..<Int(fmt.channelCount)).map { UnsafeBufferPointer(start: data[$0], count: frames) }
        return mono(chans, channel: channel)
    }

    static func mono(_ list: UnsafeMutableAudioBufferListPointer) -> [Float] {
        var chans: [UnsafeBufferPointer<Float>] = []
        for b in list {
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let ch = max(Int(b.mNumberChannels), 1)
            let frames = Int(b.mDataByteSize) / MemoryLayout<Float>.size / ch
            if ch == 1 {
                chans.append(UnsafeBufferPointer(start: p, count: frames))
            } else {
                let all = UnsafeBufferPointer(start: p, count: frames * ch)
                return (0..<frames).map { f in (0..<ch).reduce(Float(0)) { $0 + all[f * ch + $1] } / Float(ch) }
            }
        }
        return mono(chans, channel: 0)
    }
}
