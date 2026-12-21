import Foundation
import Testing
@testable import XToolsCore

struct JWTJSONObjectParserTests {
    private static func data(_ json: String) -> Data {
        Data(json.utf8)
    }

    @Test func acceptsDistinctMembers() throws {
        let object = try JWTJSONObjectParser.parse(Self.data(#"{"alg":"HS256","typ":"JWT","kid":"k1"}"#))
        #expect(object as? [String: Any]? != nil)
    }

    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian])
    func rejectsNonUTF8JSON(_ encoding: String.Encoding) throws {
        let bytes = try #require(#"{"sub":"用户"}"#.data(using: encoding))
        #expect(throws: JWTJSONObjectParser.ParseFailure.invalidEncoding) {
            _ = try JWTJSONObjectParser.parse(bytes)
        }
    }

    @Test func acceptsUTF8WithEscapedControlCharacters() throws {
        let value = try JWTJSONObjectParser.parse(Self.data(#"{"sub":"用户\u0000"}"#))
        #expect((value as? [String: String])?["sub"] == "用户\0")
    }

    @Test func detectsTopLevelDuplicate() {
        #expect(throws: JWTJSONObjectParser.ParseFailure.duplicateKey) {
            _ = try JWTJSONObjectParser.parse(Self.data(#"{"alg":"none","alg":"HS256"}"#))
        }
    }

    @Test func detectsNestedDuplicate() {
        #expect(throws: JWTJSONObjectParser.ParseFailure.duplicateKey) {
            _ = try JWTJSONObjectParser.parse(Self.data(#"{"sub":"x","ctx":{"a":1,"a":2}}"#))
        }
    }

    @Test func sameKeyNameInDifferentObjectsIsNotDuplicate() throws {
        _ = try JWTJSONObjectParser.parse(Self.data(#"{"a":{"x":1},"b":{"x":2}}"#))
    }

    @Test func duplicateStringsInsideArraysAreNotDuplicate() throws {
        _ = try JWTJSONObjectParser.parse(Self.data(#"{"list":["x","x","x"]}"#))
    }

    @Test func escapeDecodedEquivalenceCountsAsDuplicate() {
        #expect(throws: JWTJSONObjectParser.ParseFailure.duplicateKey) {
            _ = try JWTJSONObjectParser.parse(Self.data(#"{"a":1,"\u0061":2}"#))
        }
    }

    @Test func escapedKeyWithDifferentLiteralKeyIsNotDuplicate() throws {
        _ = try JWTJSONObjectParser.parse(Self.data(#"{"\u0061":1,"b":2}"#))
    }

    @Test func astralKeyFromSurrogateEscapesDetectsDuplicate() {
        #expect(throws: JWTJSONObjectParser.ParseFailure.duplicateKey) {
            _ = try JWTJSONObjectParser.parse(Self.data(#"{"😀":1,"\ud83d\ude00":2}"#))
        }
    }

    @Test func valueStringsMayRepeat() throws {
        _ = try JWTJSONObjectParser.parse(Self.data(#"{"a":"x","b":"x"}"#))
    }

    @Test func malformedJSONIsDeferredToSerialization() {
        for malformed in [#"{"a":1"#, #"{"a" 1}"#, #"{["x","x"]}"#, #"not json"#, ""] {
            do {
                _ = try JWTJSONObjectParser.parse(Self.data(malformed))
                Issue.record("畸形 JSON 不应被接受：\(malformed)")
            } catch let failure as JWTJSONObjectParser.ParseFailure {
                Issue.record("畸形输入不应报重复键：\(malformed) → \(failure)")
            } catch {
            }
        }
    }

    @Test func nonObjectJSONPassesScan() throws {
        _ = try JWTJSONObjectParser.parse(Self.data(#"[1,2,3]"#))
        do {
            _ = try JWTJSONObjectParser.parse(Self.data("123"))
        } catch let failure as JWTJSONObjectParser.ParseFailure {
            Issue.record("标量输入不应报重复键：\(failure)")
        } catch {
        }
    }

    @Test func deeplyNestedInputDoesNotTrap() throws {
        let depth = 300
        let json = String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth)
        _ = try JWTJSONObjectParser.parse(Self.data(json))
    }
}
