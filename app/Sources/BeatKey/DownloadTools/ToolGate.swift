import Foundation

final class DownloadToolsGate {
    enum Outcome: Equatable {
        case ready
        case notNow
        case failed(String)
    }

    static let shared = DownloadToolsGate.app(.appDefault())

    static func app(_ rt: Runtime) -> DownloadToolsGate {
        DownloadToolsGate(missing: { rt.missingTools }, ask: ToolsPrompt.ask,
                          fetch: { tools, progress in try ToolFetcher(runtime: rt).install(tools, progress: progress) })
    }

    private struct Waiter {
        let progress: (String) -> Void
        let done: (Outcome) -> Void
    }

    private let missing: () -> [DownloadTool]
    private let ask: ([DownloadTool]) -> Bool
    private let fetch: ([DownloadTool], @escaping (String) -> Void) throws -> Void
    private var waiters: [Waiter]?

    init(missing: @escaping () -> [DownloadTool], ask: @escaping ([DownloadTool]) -> Bool,
         fetch: @escaping ([DownloadTool], @escaping (String) -> Void) throws -> Void) {
        self.missing = missing
        self.ask = ask
        self.fetch = fetch
    }

    func ensure(progress: @escaping (String) -> Void, done: @escaping (Outcome) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let me = Waiter(progress: progress, done: done)
        if waiters != nil { waiters?.append(me); return }
        let need = missing()
        guard !need.isEmpty else { done(.ready); return }
        waiters = [me]
        let names = need.map(\.displayName).joined(separator: ", ")
        AppLog.log("download tools: \(names) not installed; asking")
        guard ask(need) else {
            AppLog.log("download tools: Not now; link downloads stay off until the next link")
            finish(.notNow)
            return
        }
        AppLog.log("download tools: Get It; fetching \(names)")
        forward(ToolFetcher.stage(need[0], percent: nil))
        Runtime.maintenanceQueue.async {
            var outcome = Outcome.ready
            do {
                try self.fetch(need) { s in DispatchQueue.main.async { self.forward(s) } }
            } catch let f as ToolFetchFailure {
                outcome = .failed(f.userMessage)
            } catch {
                AppLog.log("download tools: FAILED: \(error)")
                outcome = .failed("Beat Key couldn't get \(names). Try again later.")
            }
            DispatchQueue.main.async { self.finish(outcome) }
        }
    }

    private func forward(_ stage: String) {
        waiters?.forEach { $0.progress(stage) }
    }

    private func finish(_ outcome: Outcome) {
        let all = waiters ?? []
        waiters = nil
        all.forEach { $0.done(outcome) }
    }
}
