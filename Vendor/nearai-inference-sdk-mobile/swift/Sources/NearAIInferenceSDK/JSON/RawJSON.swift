/// A parsed value that keeps its exact bytes.
struct RawJSON {
    struct TapeOutput: JSONOutput {
        struct Node {
            let start: Int
            var end: Int
            var link: Int
        }

        fileprivate private(set) var nodes: [Node] = []
        fileprivate private(set) var strings: [String] = []

        private var open: [Int] = []

        mutating func open(isObject: Bool, start: Int) {
            open.append(nodes.count)
            nodes.append(Node(start: start, end: 0, link: 0))
        }

        mutating func close(end: Int) {
            let node = open.removeLast()
            nodes[node].end = end
            nodes[node].link = nodes.count
        }

        mutating func name(_ name: String, start: Int, end: Int) {
            nodes.append(Node(start: start, end: end, link: -1 - strings.count))
            strings.append(name)
        }

        mutating func string(_ value: String, start: Int, end: Int) {
            nodes.append(Node(start: start, end: end, link: strings.count))
            strings.append(value)
        }

        mutating func number(_ text: ArraySlice<UInt8>) { nodes.append(Node(start: text.startIndex, end: text.endIndex, link: 0)) }
        mutating func literal(_ value: JSONValue, start: Int, end: Int) { nodes.append(Node(start: start, end: end, link: 0)) }
    }

    final class Tape {
        fileprivate let text: [UInt8]
        private let nodes: [TapeOutput.Node]
        private let strings: [String]

        init(text: [UInt8], _ output: TapeOutput) {
            self.text = text
            nodes = output.nodes
            strings = output.strings
        }

        fileprivate func first(_ node: Int) -> UInt8 { text[nodes[node].start] }

        fileprivate func bytes(_ node: Int) -> ArraySlice<UInt8> { text[nodes[node].start..<nodes[node].end] }

        private func isName(_ node: Int) -> Bool { first(node) == UInt8(ascii: "\"") && nodes[node].link < 0 }

        fileprivate func string(_ node: Int) -> String { strings[isName(node) ? -1 - nodes[node].link : nodes[node].link] }

        fileprivate func next(_ node: Int) -> Int {
            switch first(node) {
            case UInt8(ascii: "{"), UInt8(ascii: "["): nodes[node].link
            default: node + 1
            }
        }

        fileprivate func replay<Output: JSONOutput>(_ node: Int, to output: inout Output) {
            var inside: [Int] = []
            let last = next(node)
            var at = node
            while true {
                while let container = inside.last, next(container) == at {
                    inside.removeLast()
                    output.close(end: nodes[container].end)
                }
                if at == last { return }
                let start = nodes[at].start, end = nodes[at].end
                switch first(at) {
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    output.open(isObject: first(at) == UInt8(ascii: "{"), start: start)
                    inside.append(at)
                case UInt8(ascii: "\""):
                    if isName(at) { output.name(string(at), start: start, end: end) } else { output.string(string(at), start: start, end: end) }
                case UInt8(ascii: "t"): output.literal(.bool(true), start: start, end: end)
                case UInt8(ascii: "f"): output.literal(.bool(false), start: start, end: end)
                case UInt8(ascii: "n"): output.literal(.null, start: start, end: end)
                default: output.number(bytes(at))
                }
                at += 1
            }
        }
    }

    private let tape: Tape
    private let node: Int

    init(tape: Tape, node: Int) {
        self.tape = tape
        self.node = node
    }

    private var first: UInt8 { tape.first(node) }

    var bytes: ArraySlice<UInt8> { tape.bytes(node) }

    var value: JSONValue {
        var tree = GoJSON.TreeOutput()
        tape.replay(node, to: &tree)
        guard let value = tree.result else { preconditionFailure("a value that was read has an end") }
        return value
    }

    var isNull: Bool { first == UInt8(ascii: "n") }

    var string: String? { first == UInt8(ascii: "\"") ? tape.string(node) : nil }

    var bool: Bool? {
        switch first {
        case UInt8(ascii: "t"): true
        case UInt8(ascii: "f"): false
        default: nil
        }
    }

    var number: String? {
        switch first {
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): String(decoding: bytes, as: UTF8.self)
        default: nil
        }
    }

    var holdsNumberOutsideFloat64: Bool {
        var pending = [self]
        while let value = pending.popLast() {
            if let text = value.number {
                guard let number = Double(text), number.isFinite else { return true }
            } else if let members = value.members() {
                pending.append(contentsOf: members.map(\.value))
            } else if let elements = value.elements() {
                pending.append(contentsOf: elements)
            }
        }
        return false
    }

    func members() -> [(name: String, value: RawJSON)]? {
        guard first == UInt8(ascii: "{") else { return nil }
        var out: [(name: String, value: RawJSON)] = []
        let end = tape.next(node)
        var name = node + 1
        while name < end {
            out.append((tape.string(name), RawJSON(tape: tape, node: name + 1)))
            name = tape.next(name + 1)
        }
        return out
    }

    func elements() -> [RawJSON]? {
        guard first == UInt8(ascii: "[") else { return nil }
        var out: [RawJSON] = []
        let end = tape.next(node)
        var element = node + 1
        while element < end {
            out.append(RawJSON(tape: tape, node: element))
            element = tape.next(element)
        }
        return out
    }
}
