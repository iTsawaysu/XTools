import XToolsCore
import Foundation

typealias RegexMatchOperation = @Sendable (
    _ pattern: String,
    _ text: String,
    _ flags: String
) throws -> RegexMatcher.Report

@MainActor
final class RegexExecutionSession: ObservableModel {
    let objectWillChange = ChangeSignal()
    struct MatchOutput: Equatable {
        let report: RegexMatcher.Report
        let sourceText: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            ExactUTF8Identity.isExactlyEqual(lhs.sourceText, rhs.sourceText)
                && ExactUTF8Identity.isExactlyEqual(lhs.report.pattern, rhs.report.pattern)
                && lhs.report == rhs.report
        }
    }

    enum State: Equatable {
        case idle
        case running
        case succeeded(MatchOutput)
        case failed(String)

        var result: MatchOutput? {
            guard case .succeeded(let result) = self else { return nil }
            return result
        }

        var error: String? {
            guard case .failed(let message) = self else { return nil }
            return message
        }
    }

    @ObservedState private(set) var state: State = .idle

    private let workGate = AsyncWorkGate()

    func invalidate() {
        workGate.invalidate()
        state = .idle
    }

    func run(
        pattern: String,
        text: String,
        flags: String,
        operation: @escaping RegexMatchOperation = RegexExecutionSession.defaultOperation
    ) {
        let token = workGate.invalidate()
        guard !pattern.isEmpty else {
            state = .idle
            return
        }

        state = .running
        workGate.runDetached { [operation] in
            do {
                return Outcome.success(try operation(pattern, text, flags))
            } catch is CancellationError {
                return .cancelled
            } catch let error as RegexMatcher.MatcherError {
                return .failure(error)
            } catch {
                DiagnosticFallbackLog.record(error, context: "RegexExecutionSession.run")
                return .unknownFailure
            }
        } publish: { [weak self] outcome in
            guard let self, self.workGate.isCurrent(token) else { return }
            switch outcome {
            case .cancelled:
                self.state = .idle
            case .success(let report):
                self.state = .succeeded(MatchOutput(report: report, sourceText: text))
            case .failure(let error):
                self.state = .failed(error.errorDescription ?? "正则匹配失败。")
            case .unknownFailure:
                self.state = .failed("正则匹配失败。")
            }
        }
    }

    nonisolated private static func defaultOperation(
        pattern: String,
        text: String,
        flags: String
    ) throws -> RegexMatcher.Report {
        try RegexMatcher.analyze(pattern: pattern, in: text, flags: flags)
    }

    private enum Outcome: Sendable {
        case cancelled
        case success(RegexMatcher.Report)
        case failure(RegexMatcher.MatcherError)
        case unknownFailure
    }
}
