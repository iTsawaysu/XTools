import XToolsCore
import Foundation
import Testing

struct JWTParserTests {
    @Test func parsesValidToken() throws {
        let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"

        let decoded = try JWTParser.parse(token)

        #expect(decoded.header.contains("alg"))
        #expect(decoded.header.contains("HS256"))
        #expect(decoded.header.contains("typ"))

        #expect(decoded.payload.contains("sub"))
        #expect(decoded.payload.contains("1234567890"))
        #expect(decoded.payload.contains("name"))
        #expect(decoded.payload.contains("John Doe"))
    }

    @Test func rejectsInvalidSegmentCount() throws {
        #expect(throws: (any Error).self) {
            _ = try JWTParser.parse("header.payload")
        }

        #expect(throws: (any Error).self) {
            _ = try JWTParser.parse("a.b.c.d")
        }
    }

    @Test func rejectsEmptyHeader() throws {
        #expect(throws: JWTParser.ParseError.emptyHeader) {
            _ = try JWTParser.parse(".payload.signature")
        }
    }

    @Test func rejectsEmptyPayload() throws {
        #expect(throws: JWTParser.ParseError.emptyPayload) {
            _ = try JWTParser.parse("header..signature")
        }
    }

    @Test func rejectsInvalidBase64() throws {
        #expect(throws: (any Error).self) {
            _ = try JWTParser.parse("not-base64.not-base64.signature")
        }
    }

    @Test func rejectsDuplicateJSONMember() throws {
        let header = Self.base64URL(#"{"alg":"HS256","alg":"none"}"#)
        let payload = Self.base64URL(#"{"sub":"x"}"#)

        #expect(throws: JWTParser.ParseError.duplicateJSONMember) {
            _ = try JWTParser.parse("\(header).\(payload).signature")
        }
        #expect(
            JWTParser.ParseError.duplicateJSONMember.errorDescription == "JWT Header 或 Payload 的成员名存在重复，无法明确判定取值。"
        )
    }

    @Test func rejectsInvalidJSON() throws {
        let invalidJSON = "aGVsbG8"
        #expect(throws: JWTParser.ParseError.invalidJSON) {
            _ = try JWTParser.parse("\(invalidJSON).\(invalidJSON).signature")
        }
    }

    @Test func rejectsNonBase64URLJWTSegments() throws {
        let object = Self.base64URL(#"{"sub":"1234"}"#)

        #expect(throws: JWTParser.ParseError.invalidBase64) {
            _ = try JWTParser.parse("\(object)=.\(object).signature")
        }

        #expect(throws: JWTParser.ParseError.invalidBase64) {
            _ = try JWTParser.parse("\(object)+.\(object).signature")
        }

        #expect(throws: JWTParser.ParseError.invalidBase64) {
            _ = try JWTParser.parse("\(object).\(object.prefix(4)) \n\(object.dropFirst(4)).signature")
        }
    }

    @Test func rejectsJSONArraysBecauseJWTSegmentsMustBeObjects() throws {
        let array = Self.base64URL("[1,2]")
        let object = Self.base64URL(#"{"sub":"1234"}"#)

        #expect(throws: JWTParser.ParseError.invalidJSON) {
            _ = try JWTParser.parse("\(array).\(object).signature")
        }

        #expect(throws: JWTParser.ParseError.invalidJSON) {
            _ = try JWTParser.parse("\(object).\(array).signature")
        }
    }

    @Test func decodesBase64URLPadding() throws {
        let token = "eyJ0ZXN0IjoidmFsdWUifQ.eyJ0ZXN0IjoidmFsdWUifQ.sig"
        let decoded = try JWTParser.parse(token)

        #expect(decoded.header.contains("test"))
        #expect(decoded.header.contains("value"))
        #expect(decoded.payload.contains("test"))
    }

    private static func base64URL(_ string: String) -> String {
        Data(string.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
