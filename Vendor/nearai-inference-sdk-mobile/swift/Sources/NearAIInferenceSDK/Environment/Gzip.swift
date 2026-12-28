import Foundation

/// Decodes every member and checks each CRC and length.
enum Gzip {
    enum Failure: Error, Equatable {
        case tooLarge
        case invalid(String)
    }

    static func looksLikeGzip(_ body: [UInt8]) -> Bool {
        body.count >= 3 && body[0] == 0x1f && body[1] == 0x8b && body[2] == 8
    }

    static func decode(_ body: [UInt8], limit: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        var at = 0
        repeat {
            guard body.count - at >= 10, body[at] == 0x1f, body[at + 1] == 0x8b, body[at + 2] == 8 else { throw Failure.invalid("not a gzip header") }
            let flags = body[at + 3]
            guard flags & 0xe0 == 0 else { throw Failure.invalid("reserved header flags") }
            let headerStart = at
            at += 10
            if flags & 4 != 0 {
                guard body.count - at >= 2 else { throw Failure.invalid("the header ends early") }
                let length = Int(body[at]) | Int(body[at + 1]) << 8
                at += 2
                guard body.count - at >= length else { throw Failure.invalid("the header ends early") }
                at += length
            }
            for flag: UInt8 in [8, 16] where flags & flag != 0 {
                while true {
                    guard at < body.count else { throw Failure.invalid("the header ends early") }
                    at += 1
                    if body[at - 1] == 0 { break }
                }
            }
            if flags & 2 != 0 {
                guard body.count - at >= 2 else { throw Failure.invalid("the header ends early") }
                guard crc32(body[headerStart..<at]) & 0xffff == UInt32(body[at]) | UInt32(body[at + 1]) << 8 else {
                    throw Failure.invalid("the header's checksum is wrong")
                }
                at += 2
            }
            let memberStart = out.count
            var inflater = Inflater(input: body, at: at, memberStart: memberStart, limit: limit)
            try inflater.run(into: &out)
            at = inflater.at
            guard body.count - at >= 8 else { throw Failure.invalid("the trailer ends early") }
            func le32(_ i: Int) -> UInt32 { UInt32(body[i]) | UInt32(body[i + 1]) << 8 | UInt32(body[i + 2]) << 16 | UInt32(body[i + 3]) << 24 }
            guard le32(at) == crc32(out[memberStart...]) else { throw Failure.invalid("the data's checksum is wrong") }
            guard le32(at + 4) == UInt32(truncatingIfNeeded: out.count - memberStart) else { throw Failure.invalid("the data's length is wrong") }
            at += 8
        } while at < body.count
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        var c: UInt32 = 0xffff_ffff
        for byte in bytes { c = crcTable[Int((c ^ UInt32(byte)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xffff_ffff
    }

    private struct Huffman {
        var count = [Int](repeating: 0, count: 16)
        var symbol: [Int] = []

        init(lengths: ArraySlice<Int>) throws {
            for length in lengths { count[length] += 1 }
            var left = 1
            for length in 1...15 {
                left = left << 1 - count[length]
                if left < 0 { throw Failure.invalid("an over-subscribed Huffman code") }
            }
            complete = left == 0
            var offset = [Int](repeating: 0, count: 16)
            for length in 1..<15 { offset[length + 1] = offset[length] + count[length] }
            symbol = [Int](repeating: 0, count: lengths.count)
            for (index, length) in lengths.enumerated() where length != 0 {
                symbol[offset[length]] = index
                offset[length] += 1
            }
        }

        let complete: Bool
    }

    private struct Inflater {
        let input: [UInt8]
        var at: Int
        let memberStart: Int
        let limit: Int
        private var bitBuffer: UInt32 = 0
        private var bitCount = 0

        init(input: [UInt8], at: Int, memberStart: Int, limit: Int) {
            self.input = input
            self.at = at
            self.memberStart = memberStart
            self.limit = limit
        }

        private mutating func bits(_ need: Int) throws -> Int {
            while bitCount < need {
                guard at < input.count else { throw Failure.invalid("the stream ends early") }
                bitBuffer |= UInt32(input[at]) << UInt32(bitCount)
                at += 1
                bitCount += 8
            }
            let value = Int(bitBuffer & (UInt32(1) << UInt32(need) - 1))
            bitBuffer >>= UInt32(need)
            bitCount -= need
            return value
        }

        private mutating func decode(_ h: Huffman) throws -> Int {
            var code = 0
            var first = 0
            var index = 0
            for length in 1...15 {
                code |= try bits(1)
                let count = h.count[length]
                if code - count < first { return h.symbol[index + (code - first)] }
                index += count
                first += count
                first <<= 1
                code <<= 1
            }
            throw Failure.invalid("a code that is not in the Huffman code")
        }

        private func append(_ byte: UInt8, to out: inout [UInt8]) throws {
            if out.count >= limit { throw Failure.tooLarge }
            out.append(byte)
        }

        private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        private static let distanceBase = [
            1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
        ]
        private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
        private static let lengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

        private mutating func codes(_ literals: Huffman, _ distances: Huffman, into out: inout [UInt8]) throws {
            while true {
                let symbol = try decode(literals)
                if symbol < 256 {
                    try append(UInt8(symbol), to: &out)
                } else if symbol == 256 {
                    return
                } else {
                    guard symbol - 257 < 29 else { throw Failure.invalid("a length symbol that does not exist") }
                    let length = Self.lengthBase[symbol - 257] + (try bits(Self.lengthExtra[symbol - 257]))
                    let distanceSymbol = try decode(distances)
                    guard distanceSymbol < 30 else { throw Failure.invalid("a distance symbol that does not exist") }
                    let distance = Self.distanceBase[distanceSymbol] + (try bits(Self.distanceExtra[distanceSymbol]))
                    guard distance <= out.count - memberStart else { throw Failure.invalid("a distance before the start of the data") }
                    if out.count + length > limit { throw Failure.tooLarge }
                    for _ in 0..<length { out.append(out[out.count - distance]) }
                }
            }
        }

        private mutating func stored(into out: inout [UInt8]) throws {
            bitBuffer = 0
            bitCount = 0
            guard input.count - at >= 4 else { throw Failure.invalid("the stream ends early") }
            let length = Int(input[at]) | Int(input[at + 1]) << 8
            guard length == ~(Int(input[at + 2]) | Int(input[at + 3]) << 8) & 0xffff else { throw Failure.invalid("a stored block whose lengths disagree") }
            at += 4
            guard input.count - at >= length else { throw Failure.invalid("the stream ends early") }
            if out.count + length > limit { throw Failure.tooLarge }
            out.append(contentsOf: input[at..<(at + length)])
            at += length
        }

        private mutating func dynamic(into out: inout [UInt8]) throws {
            let literalCount = try bits(5) + 257
            let distanceCount = try bits(5) + 1
            let lengthCount = try bits(4) + 4
            guard literalCount <= 286, distanceCount <= 30 else { throw Failure.invalid("too many codes") }
            var lengths = [Int](repeating: 0, count: 19)
            for index in 0..<lengthCount { lengths[Self.lengthOrder[index]] = try bits(3) }
            let lengthCode = try Huffman(lengths: lengths[...])
            guard lengthCode.complete else { throw Failure.invalid("an incomplete code for the code lengths") }
            lengths = [Int](repeating: 0, count: literalCount + distanceCount)
            var index = 0
            while index < literalCount + distanceCount {
                let symbol = try decode(lengthCode)
                if symbol < 16 {
                    lengths[index] = symbol
                    index += 1
                    continue
                }
                var value = 0
                var times: Int
                if symbol == 16 {
                    guard index > 0 else { throw Failure.invalid("a repeat with nothing to repeat") }
                    value = lengths[index - 1]
                    times = 3 + (try bits(2))
                } else if symbol == 17 {
                    times = 3 + (try bits(3))
                } else {
                    times = 11 + (try bits(7))
                }
                guard index + times <= literalCount + distanceCount else { throw Failure.invalid("more code lengths than codes") }
                while times > 0 {
                    lengths[index] = value
                    index += 1
                    times -= 1
                }
            }
            guard lengths[256] != 0 else { throw Failure.invalid("no end-of-block code") }
            let literals = try Huffman(lengths: lengths[..<literalCount])
            guard literals.complete || literalCount == literals.count[0] + literals.count[1] else { throw Failure.invalid("an incomplete literal code") }
            let distances = try Huffman(lengths: lengths[literalCount...])
            guard distances.complete || distanceCount == distances.count[0] + distances.count[1] else { throw Failure.invalid("an incomplete distance code") }
            try codes(literals, distances, into: &out)
        }

        private static let fixedLiterals = try! Huffman(lengths: ((0..<144).map { _ in 8 } + (144..<256).map { _ in 9 } + (256..<280).map { _ in 7 } + (280..<288).map { _ in 8 })[...])
        private static let fixedDistances = try! Huffman(lengths: [Int](repeating: 5, count: 30)[...])

        mutating func run(into out: inout [UInt8]) throws {
            var last = false
            while !last {
                last = try bits(1) == 1
                switch try bits(2) {
                case 0: try stored(into: &out)
                case 1: try codes(Self.fixedLiterals, Self.fixedDistances, into: &out)
                case 2: try dynamic(into: &out)
                default: throw Failure.invalid("the reserved block type")
                }
            }
            at -= bitCount / 8
            bitBuffer = 0
            bitCount = 0
        }
    }
}
