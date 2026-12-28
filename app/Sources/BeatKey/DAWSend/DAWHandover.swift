import Foundation

enum DAWHandover {
    private static var paths: Set<String> = []

    private static func key(_ file: URL) -> String { file.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() }

    static func add(_ files: [URL], from daw: DAW) {
        paths.formUnion(files.map(key))
        AppLog.log("intake: \(files.count) file(s) handed over by \(daw.name); their names stay as they are")
    }

    static func holds(_ file: URL) -> Bool { paths.contains(key(file)) }
}
