import XCTest
@testable import Cotabby

/// The policy reads untrusted file headers, so these build small GGUF headers byte by byte: the
/// cases that must add a start token, those that must not, and damaged files.
final class GGUFStartTokenPolicyTests: XCTestCase {
    private static let template = "{{- bos_token -}}\n{%- set x = false -%}"

    func test_returnsStartTokenWhenTemplateWritesItButTokenizerDoesNot() {
        XCTAssertEqual(GGUFStartTokenPolicy.missingStartToken(in: header()), 124_894)
        XCTAssertEqual(GGUFStartTokenPolicy.missingStartToken(in: header(template: "{{ bos_token }}Hi")), 124_894)
    }

    func test_returnsNilWhenNothingIsMissing() {
        // The tokenizer already adds it, so a second one would be wrong.
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: header(addsStartToken: true)))
        // Unstated: llama.cpp picks a default per tokenizer that the header does not reveal.
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: header(addsStartToken: nil)))
        // Qwen: a start token id exists, but the model was never trained to open with it.
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: header(template: "{%- if tools %}{{ bos_token }}")))
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: header(template: nil)))
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: header(startTokenID: nil)))
    }

    /// Every truncation point must read as "unknown" without trapping, as must absurd lengths.
    func test_damagedHeadersReturnNil() {
        let complete = header()
        for length in 0..<complete.count {
            XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: complete.prefix(length)), "length \(length)")
        }
        var hugeString = Data("GGUF".utf8)
        hugeString.append(number: UInt32(3))
        hugeString.append(number: UInt64(0))
        hugeString.append(number: UInt64(1))
        hugeString.append(number: UInt64.max)
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: hugeString))
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(in: Data("not a model".utf8)))
        XCTAssertNil(GGUFStartTokenPolicy.missingStartToken(inModelAt: URL(fileURLWithPath: "/nonexistent.gguf")))
    }

    /// The template is last, as in the published LFM3 files, so reading it means stepping over
    /// every value type that comes first.
    private func header(
        startTokenID: UInt32? = 124_894,
        addsStartToken: Bool? = false,
        template: String? = GGUFStartTokenPolicyTests.template
    ) -> Data {
        var entries: [Data] = []
        func entry(_ key: String, type: UInt32, _ write: (inout Data) -> Void) {
            var data = Data()
            data.append(string: key)
            data.append(number: type)
            write(&data)
            entries.append(data)
        }
        entry("general.architecture", type: 8) { $0.append(string: "lfm3") }
        entry("lfm3.context_length", type: 10) { $0.append(number: UInt64(128_000)) }
        entry("tokenizer.ggml.tokens", type: 9) {
            $0.append(number: UInt32(8))
            $0.append(number: UInt64(2))
            $0.append(string: "a")
            $0.append(string: "é")
        }
        entry("tokenizer.ggml.token_type", type: 9) {
            $0.append(number: UInt32(5))
            $0.append(number: UInt64(2))
            $0.append(number: Int32(1))
            $0.append(number: Int32(3))
        }
        if let startTokenID { entry("tokenizer.ggml.bos_token_id", type: 4) { $0.append(number: startTokenID) } }
        if let addsStartToken { entry("tokenizer.ggml.add_bos_token", type: 7) { $0.append(number: UInt8(addsStartToken ? 1 : 0)) } }
        if let template { entry("tokenizer.chat_template", type: 8) { $0.append(string: template) } }

        var data = Data("GGUF".utf8)
        data.append(number: UInt32(3))
        data.append(number: UInt64(287))
        data.append(number: UInt64(entries.count))
        return entries.reduce(into: data) { $0.append($1) }
    }
}

private extension Data {
    mutating func append<Value: FixedWidthInteger>(number: Value) {
        Swift.withUnsafeBytes(of: number.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append(string: String) {
        append(number: UInt64(string.utf8.count))
        append(contentsOf: string.utf8)
    }
}
