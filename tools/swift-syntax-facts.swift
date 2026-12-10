import Foundation
import SwiftParser
import SwiftSyntax

struct SyntaxFact: Encodable {
    let kind: String
    let path: String
    let line: Int
    let name: String
    let value: String?
    let owner: String?
    let conditional: Bool?

    init(kind: String, path: String, line: Int, name: String,
         value: String? = nil, owner: String? = nil, conditional: Bool? = nil) {
        self.kind = kind
        self.path = path
        self.line = line
        self.name = name
        self.value = value
        self.owner = owner
        self.conditional = conditional
    }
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

func terminalName(_ expression: ExprSyntax) -> String? {
    let expression = unparenthesized(expression)
    let token = expression.as(DeclReferenceExprSyntax.self)?.baseName
        ?? expression.as(MemberAccessExprSyntax.self)?.declName.baseName
    return token.map(identifierName)
}

func isToolIDType(_ type: TypeSyntax) -> Bool {
    if let identifier = type.as(IdentifierTypeSyntax.self) {
        return identifierName(identifier.name) == "ToolID" && identifier.genericArgumentClause == nil
    }
    if let member = type.as(MemberTypeSyntax.self) {
        return identifierName(member.name) == "ToolID" && member.genericArgumentClause == nil
    }
    return false
}

// Decode only the literal forms whose ToolID context is explicit at the caller.
func staticToolIDValue(_ expression: ExprSyntax) -> String? {
    let expression = unparenthesized(expression)
    if let literal = expression.as(StringLiteralExprSyntax.self) {
        return literal.representedLiteralValue
    }
    guard let call = expression.as(FunctionCallExprSyntax.self),
          call.arguments.count == 1,
          let argument = call.arguments.first,
          let label = argument.label.map(identifierName),
          label == "rawValue" || label == "stringLiteral" else { return nil }

    let callee = unparenthesized(call.calledExpression)
    let isToolID: Bool
    if terminalName(callee) == "ToolID" {
        isToolID = true
    } else if let member = callee.as(MemberAccessExprSyntax.self),
              identifierName(member.declName.baseName) == "init" {
        if let base = member.base {
            isToolID = terminalName(base) == "ToolID"
        } else {
            isToolID = true
        }
    } else {
        isToolID = false
    }
    guard isToolID else { return nil }
    return unparenthesized(argument.expression).as(StringLiteralExprSyntax.self)?.representedLiteralValue
}

func nominalName(_ node: Syntax) -> String? {
    if let declaration = node.as(StructDeclSyntax.self) { return identifierName(declaration.name) }
    if let declaration = node.as(EnumDeclSyntax.self) { return identifierName(declaration.name) }
    if let declaration = node.as(ClassDeclSyntax.self) { return identifierName(declaration.name) }
    if let declaration = node.as(ActorDeclSyntax.self) { return identifierName(declaration.name) }
    return nil
}

func toolIDOwner(_ declaration: VariableDeclSyntax) -> (name: String, conditional: Bool)? {
    var ancestor = declaration.parent
    var names: [String] = []
    var foundMemberOwner = false
    var conditional = false
    while let node = ancestor {
        // Local types and extension ancestry are outside the global owner contract.
        if node.is(CodeBlockSyntax.self) || node.is(ClosureExprSyntax.self)
            || node.is(AccessorBlockSyntax.self) || node.is(ExtensionDeclSyntax.self) { return nil }
        if node.is(IfConfigDeclSyntax.self) { conditional = true }
        if !foundMemberOwner, let members = node.as(MemberBlockSyntax.self) {
            guard let parent = members.parent, nominalName(parent) != nil else { return nil }
            foundMemberOwner = true
        }
        if let name = nominalName(node) { names.append(name) }
        ancestor = node.parent
    }
    guard foundMemberOwner, !names.isEmpty else { return nil }
    return (names.reversed().joined(separator: "."), conditional)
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

    override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
        guard case .identifier = token.tokenKind else { return .skipChildren }
        let name = identifierName(token)
        switch name {
        case "NSHostingView", "NSHostingController", "NSHostingSceneRepresentation", "NSViewRepresentable",
             "NSViewControllerRepresentable", "UIHostingController", "UIHostingConfiguration":
            facts.append(SyntaxFact(kind: "ui-bridge", path: path,
                line: converter.location(for: token.positionAfterSkippingLeadingTrivia).line, name: name))
        default:
            break
        }
        return .skipChildren
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        if identifierName(node.bindingSpecifier) == "let",
           node.modifiers.contains(where: { identifierName($0.name) == "static" }),
           let owner = toolIDOwner(node) {
            for binding in node.bindings {
                guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
                      identifierName(identifier) == "toolID",
                      let type = binding.typeAnnotation?.type, isToolIDType(type),
                      let initializer = binding.initializer,
                      let value = staticToolIDValue(initializer.value) else { continue }
                facts.append(SyntaxFact(kind: "tool-id-owner", path: path,
                    line: converter.location(for: identifier.positionAfterSkippingLeadingTrivia).line,
                    name: "toolID", value: value, owner: owner.name, conditional: owner.conditional))
            }
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let calledExpression = unparenthesized(node.calledExpression)
        let name = terminalName(calledExpression)
        let registeredTool: Bool
        if name == "RegisteredTool" {
            registeredTool = true
        } else if name == "init",
                  let member = calledExpression.as(MemberAccessExprSyntax.self),
                  let base = member.base {
            registeredTool = terminalName(base) == "RegisteredTool"
        } else {
            registeredTool = false
        }
        for argument in node.arguments {
            guard let label = argument.label,
                  let value = staticToolIDValue(argument.expression) else { continue }
            let argumentName = identifierName(label)
            let kind: String
            if argumentName == "toolID" {
                kind = "tool-id-argument"
            } else if registeredTool, argumentName == "id" {
                kind = "registered-tool-id"
            } else {
                continue
            }
            facts.append(SyntaxFact(kind: kind, path: path,
                line: converter.location(for: label.positionAfterSkippingLeadingTrivia).line,
                name: argumentName, value: value))
        }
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
