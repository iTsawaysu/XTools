import Foundation

public protocol FormatDiagnosticProviding: Error {
    var diagnostic: FormatDiagnostic { get }
}

public enum FormatOutcome<Value> {
    case empty
    case produced(Value)
    case failed(FormatDiagnostic)
}

extension FormatOutcome: Equatable where Value: Equatable {}
extension FormatOutcome: Sendable where Value: Sendable {}

public enum FormatRunner {
    public static func run<Value>(
        _ input: String,
        produce: (String) throws -> Value
    ) -> FormatOutcome<Value> {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .empty
        }

        do {
            return .produced(try produce(input))
        } catch is CancellationError {
            return .empty
        } catch let error as FormatDiagnosticProviding {
            return .failed(error.diagnostic)
        } catch {
            DiagnosticFallbackLog.record(error, context: "FormatRunner.run")
            return .failed(FormatDiagnostic(formatName: "", message: "格式化失败，输入内容无法解析"))
        }
    }
}

public struct FormatBinding: Equatable, Sendable {
    public var output: String
    public var error: String?
    public var warning: String?
    public var diagnostic: FormatDiagnostic?

    public init(
        output: String = "",
        error: String? = nil,
        warning: String? = nil,
        diagnostic: FormatDiagnostic? = nil
    ) {
        self.output = output
        self.error = error
        self.warning = warning
        self.diagnostic = diagnostic
    }
}

public extension FormatOutcome {
    func binding(
        text: (Value) -> String,
        warning: (Value) -> String? = { _ in nil }
    ) -> FormatBinding {
        switch self {
        case .empty:
            return FormatBinding(output: "", error: nil, warning: nil, diagnostic: nil)
        case .produced(let value):
            return FormatBinding(output: text(value), error: nil, warning: warning(value), diagnostic: nil)
        case .failed(let diagnostic):
            return FormatBinding(output: "", error: diagnostic.workspaceMessage, warning: nil, diagnostic: diagnostic)
        }
    }
}

extension JSONFormatting.FormattingError: FormatDiagnosticProviding {}
extension XMLFormatting.FormattingError: FormatDiagnosticProviding {}
extension YAMLPrettifier.ValidationError: FormatDiagnosticProviding {}
extension SQLFormatting.ValidationError: FormatDiagnosticProviding {}
