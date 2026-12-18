import Foundation

public enum PluginChord {
    public static let name = Notification.Name("com.jshriver.beatkey.chord")
    public static let proto = 1

    public enum Move: String { case copied, dragged }

    public struct Message: Equatable {
        public var move: Move
        public var notes: [Int]
        public var bars: Int
        public var clipboard: Int
        public var window: [Double]

        public init(move: Move, notes: [Int], bars: Int, clipboard: Int = 0, window: [Double] = []) {
            self.move = move
            self.notes = notes
            self.bars = bars
            self.clipboard = clipboard
            self.window = window
        }

        public var userInfo: [String: Any] {
            ["proto": PluginChord.proto, "move": move.rawValue, "notes": notes, "bars": bars, "clipboard": clipboard, "window": window]
        }

        public var frame: CGRect? {
            window.count == 4 ? CGRect(x: window[0], y: window[1], width: window[2], height: window[3]) : nil
        }

        public static func decode(_ info: [AnyHashable: Any]?) -> (message: Message?, refusal: String?) {
            guard let info else { return (nil, "no payload") }
            guard (info["proto"] as? NSNumber)?.intValue == PluginChord.proto else {
                return (nil, "protocol \(info["proto"] ?? "none") is unknown; update the plug-in and the app together")
            }
            guard let move = (info["move"] as? String).flatMap(Move.init(rawValue:)) else { return (nil, "neither copied nor dragged") }
            let notes = (info["notes"] as? [NSNumber])?.map(\.intValue) ?? []
            guard (1...16).contains(notes.count), notes.allSatisfy((0...127).contains) else { return (nil, "no playable notes") }
            guard let bars = (info["bars"] as? NSNumber)?.intValue, (1...16).contains(bars) else { return (nil, "no length") }
            let window = (info["window"] as? [NSNumber])?.map(\.doubleValue) ?? []
            return (Message(move: move, notes: notes, bars: bars, clipboard: (info["clipboard"] as? NSNumber)?.intValue ?? 0, window: window), nil)
        }
    }
}
