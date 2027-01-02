import Foundation

/// Finds the start token a model was trained with when its GGUF file tells the tokenizer to leave it out.
///
/// Chat templates write the start token themselves, so some conversions (every LFM3 file Liquid AI
/// publishes) set `add_bos_token` to false to avoid a second one. Cotabby continues raw text and
/// never renders the template, so those models saw no start token at all: LFM3 Omni 2B then mostly
/// returned nothing or repeated itself. `LlamaRuntimeCore` asks once per model load and puts the
/// token back itself. Only the file's metadata is read, and the file is never modified.
nonisolated enum GGUFStartTokenPolicy {
    /// The token Cotabby must add in front of every prompt, or nil when the tokenizer already adds
    /// one, the model has none, or the metadata does not clearly say.
    static func missingStartToken(inModelAt url: URL) -> Int32? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return missingStartToken(in: data)
    }

    static func missingStartToken(in data: Data) -> Int32? {
        let metadata = data.withUnsafeBytes { GGUFTokenizerMetadata(reading: $0) }
        guard let metadata, metadata.addsStartToken == false,
              let template = metadata.chatTemplate, opensWithStartToken(template)
        else {
            return nil
        }
        return metadata.startTokenID.flatMap(Int32.init(exactly:))
    }

    /// True when the template's first output is the start token: `{{- bos_token -}}`.
    private static func opensWithStartToken(_ template: String) -> Bool {
        template.range(of: #"^\s*\{\{-?\s*bos_token\s*-?\}\}"#, options: .regularExpression) != nil
    }
}

/// The three tokenizer entries the policy needs, read from a GGUF header.
///
/// Every length comes from the file, so each read is bounds-checked and a malformed header reads as
/// nil instead of trapping.
nonisolated private struct GGUFTokenizerMetadata {
    private(set) var startTokenID: UInt32?
    private(set) var addsStartToken: Bool?
    private(set) var chatTemplate: String?

    init?(reading bytes: UnsafeRawBufferPointer) {
        var reader = Reader(bytes: bytes)
        // Version 1 used 32-bit lengths; llama.cpp no longer loads it.
        guard reader.take(4).map({ $0.elementsEqual("GGUF".utf8) }) == true,
              let version = reader.integer(UInt32.self), version >= 2,
              reader.integer(UInt64.self) != nil, // tensor count
              let entryCount = reader.integer(UInt64.self)
        else {
            return nil
        }

        var index: UInt64 = 0
        while index < entryCount, startTokenID == nil || addsStartToken == nil || chatTemplate == nil {
            index += 1
            guard let key = reader.string(), let type = reader.integer(UInt32.self) else { return nil }
            switch (key, type) {
            case ("tokenizer.ggml.bos_token_id", Reader.uint32Type):
                startTokenID = reader.integer(UInt32.self)
            case ("tokenizer.ggml.add_bos_token", Reader.boolType):
                addsStartToken = reader.integer(UInt8.self).map { $0 != 0 }
            case ("tokenizer.chat_template", Reader.stringType):
                chatTemplate = reader.string()
            default:
                guard reader.skipValue(ofType: type) else { return nil }
            }
        }
    }

    private struct Reader {
        static let uint32Type: UInt32 = 4
        static let boolType: UInt32 = 7
        static let stringType: UInt32 = 8
        private static let arrayType: UInt32 = 9

        let bytes: UnsafeRawBufferPointer
        private var offset = 0

        init(bytes: UnsafeRawBufferPointer) {
            self.bytes = bytes
        }

        mutating func take(_ count: UInt64) -> UnsafeRawBufferPointer? {
            guard count <= UInt64(bytes.count - offset) else { return nil }
            let start = offset
            offset += Int(count)
            return UnsafeRawBufferPointer(rebasing: bytes[start..<offset])
        }

        mutating func integer<Value: FixedWidthInteger>(_ type: Value.Type) -> Value? {
            take(UInt64(MemoryLayout<Value>.size)).map { Value(littleEndian: $0.loadUnaligned(as: type)) }
        }

        mutating func string() -> String? {
            guard let length = integer(UInt64.self), let text = take(length) else { return nil }
            return String(bytes: text, encoding: .utf8) ?? ""
        }

        mutating func skipValue(ofType type: UInt32) -> Bool {
            if type == Self.stringType {
                return integer(UInt64.self).flatMap { take($0) } != nil
            }
            if let size = Self.scalarSize(ofType: type) {
                return take(size) != nil
            }
            // The format allows nested arrays, but llama.cpp rejects them, so none reach this point.
            guard type == Self.arrayType,
                  let element = integer(UInt32.self), element != Self.arrayType,
                  let count = integer(UInt64.self)
            else {
                return false
            }
            if let size = Self.scalarSize(ofType: element) {
                let (total, overflow) = count.multipliedReportingOverflow(by: size)
                return !overflow && take(total) != nil
            }
            var remaining = count
            while remaining > 0 {
                guard skipValue(ofType: element) else { return false }
                remaining -= 1
            }
            return true
        }

        private static func scalarSize(ofType type: UInt32) -> UInt64? {
            switch type {
            case 0, 1, boolType: return 1
            case 2, 3: return 2
            case uint32Type, 5, 6: return 4
            case 10, 11, 12: return 8
            default: return nil
            }
        }
    }
}
