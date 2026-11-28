import Foundation
import SwiftParser
import SwiftSyntax

struct SyntaxFact: Encodable {
    let kind: String
    let path: String
    let line: Int
    let name: String
}

func identifierName(_ token: TokenSyntax) -> String {
    token.text.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
}

func unparenthesized(_ expression: ExprSyntax) -> ExprSyntax {
    var result = expression
    while let tuple = result.as(TupleExprSyntax.self),
          tuple.elements.count == 1,
          let element = tuple.elements.first,
          element.label == nil {
        result = element.expression
    }
    return result
}

final class FactVisitor: SyntaxVisitor {
    let path: String
    let converter: SourceLocationConverter
    var facts: [SyntaxFact] = []

    init(tree: SourceFileSyntax, path: String) {
        self.path = path
        converter = SourceLocationConverter(fileName: path, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
        if let module = node.path.first?.name {
            let name = identifierName(module)
            facts.append(SyntaxFact(kind: "import", path: path,
                line: converter.location(for: module.positionAfterSkippingLeadingTrivia).line, name: name))
        }
        return .skipChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let calledExpression = unparenthesized(node.calledExpression)
        let callee = calledExpression.as(DeclReferenceExprSyntax.self)?.baseName
            ?? calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName
        let name = callee.map(identifierName)
        let rule: String?
        switch name {
        case "withAnimation":
            rule = "raw-with-animation"
        case "buttonStyle" where node.arguments.count == 1:
            let style = node.arguments.first.map { unparenthesized($0.expression) }?.as(MemberAccessExprSyntax.self)
            let styleName = style.map { identifierName($0.declName.baseName) }
            rule = style?.base == nil && styleName == "plain" ? "page-plain-button-style" : nil
        default:
            rule = nil
        }
        if let rule, let token = calledExpression.lastToken(viewMode: .sourceAccurate) {
            facts.append(SyntaxFact(kind: "call", path: path,
                line: converter.location(for: token.positionAfterSkippingLeadingTrivia).line, name: rule))
        }
        return .visitChildren
    }
}

var facts: [SyntaxFact] = []
for path in CommandLine.arguments.dropFirst() {
    let tree = Parser.parse(source: try String(contentsOfFile: path, encoding: .utf8))
    let visitor = FactVisitor(tree: tree, path: path)
    visitor.walk(tree)
    facts.append(contentsOf: visitor.facts)
}
facts.sort { ($0.path, $0.line, $0.kind, $0.name) < ($1.path, $1.line, $1.kind, $1.name) }
let output = try JSONEncoder().encode(facts)
FileHandle.standardOutput.write(output)
