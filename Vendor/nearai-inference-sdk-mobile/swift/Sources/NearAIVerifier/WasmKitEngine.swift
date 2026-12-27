import Dispatch
import Synchronization

// WasmKit offers no public way to cap memory growth.
@_spi(Fuzzing) internal import WasmKit

enum Shape: Sendable {
    case allocRun
    case wasiCommand
}

let wasiFunctions: [String] = [
    "random_get", "environ_get", "environ_sizes_get", "fd_read", "fd_write", "proc_exit",
]

struct WasmKitEngine: WasmEngine {
    static let shared = WasmKitEngine(moduleBytes: nil)

    private let moduleBytes: (@Sendable (VerifierModule) throws -> [UInt8])?

    private let reservesAddressSpace: Bool

    init(moduleBytes: (@Sendable (VerifierModule) throws -> [UInt8])?, reservesAddressSpace: Bool = WasmProgram.reservesAddressSpaceByDefault) {
        self.moduleBytes = moduleBytes
        self.reservesAddressSpace = reservesAddressSpace
    }

    func load(_ module: VerifierModule) throws -> any LoadedModule {
        guard let moduleBytes else {
            switch module {
            case .snpTDXVerifier: return try Self.shippedSNP.get()
            case .dcap: return try Self.shippedDCAP.get()
            }
        }
        return try Self.parse(module, bytes: try moduleBytes(module), reservesAddressSpace: reservesAddressSpace)
    }

    private static let shippedSNP = Result(catching: { () throws(VerifierError) -> WasmProgram in try shipped(.snpTDXVerifier) })
    private static let shippedDCAP = Result(catching: { () throws(VerifierError) -> WasmProgram in try shipped(.dcap) })

    private static func shipped(_ module: VerifierModule) throws(VerifierError) -> WasmProgram {
        do {
            return try parse(module, bytes: try module.bundledBytes())
        } catch let error as VerifierError {
            throw error
        } catch {
            throw VerifierError.trap(String(describing: error))
        }
    }

    private static func parse(
        _ module: VerifierModule, bytes: [UInt8], reservesAddressSpace: Bool = WasmProgram.reservesAddressSpaceByDefault
    ) throws -> WasmProgram {
        try module.checkPin(bytes)
        do {
            return try WasmProgram(bytes: bytes, shape: module.shape, reservesAddressSpace: reservesAddressSpace)
        } catch {
            throw VerifierError.engineUnavailable(reason: .selfTestFailed, detail: "the engine could not load \(module.fileName): \(error)")
        }
    }
}

final class WasmProgram: LoadedModule {
    let module: Module
    let shape: Shape
    let reservesAddressSpace: Bool
    static var reservesAddressSpaceByDefault: Bool {
        #if os(iOS)
            return false
        #else
            return true
        #endif
    }
    let imports: [String]

    init(bytes: [UInt8], shape: Shape, reservesAddressSpace: Bool = WasmProgram.reservesAddressSpaceByDefault) throws {
        self.reservesAddressSpace = reservesAddressSpace
        do {
            module = try parseWasm(bytes: bytes)
        } catch {
            throw VerifierError.trap("invalid module: \(error)")
        }
        self.shape = shape
        imports = module.imports.map { "\($0.module).\($0.name)" }
        let allowed = shape == .wasiCommand ? Set(wasiFunctions.map { "wasi_snapshot_preview1.\($0)" }) : []
        let unexpected = module.imports.filter { entry in
            guard case .function = entry.descriptor else { return true }
            return !allowed.contains("\(entry.module).\(entry.name)")
        }
        guard unexpected.isEmpty else {
            throw VerifierError.unexpectedImports(unexpected.map { "\($0.module).\($0.name)" })
        }
    }

    func callAllocRun(input: [UInt8], limits: VerifierLimits) throws -> [UInt8] {
        guard shape == .allocRun else { throw VerifierError.trap("the module is not called as alloc and run") }
        guard input.count <= limits.maxInputBytes else {
            throw VerifierError.inputTooLarge(limit: limits.maxInputBytes, actual: input.count)
        }
        return try withFreshInstance(limits: limits, imports: { _ in Imports() }) { instance in
            guard let alloc = instance.exports[function: "alloc"],
                alloc.type == FunctionType(parameters: [.i32], results: [.i32]),
                let run = instance.exports[function: "run"],
                run.type == FunctionType(parameters: [.i32, .i32], results: [.i64]),
                let memory = instance.exports[memory: "memory"]
            else {
                throw VerifierError.trap("module does not export alloc, run and memory")
            }
            let length = UInt32(input.count)
            guard case .i32(let pointer) = try alloc([.i32(length)])[0] else {
                throw VerifierError.trap("alloc returned no pointer")
            }
            try memory.withUnsafeMutableBufferPointer(offset: UInt(pointer), count: input.count) {
                $0.copyBytes(from: input)
            }
            guard case .i64(let packed) = try run([.i32(pointer), .i32(length)])[0] else {
                throw VerifierError.trap("run returned no reply")
            }
            let count = Int(packed & 0xffff_ffff)
            guard count <= limits.maxOutputBytes else {
                throw VerifierError.outputTooLarge(limit: limits.maxOutputBytes)
            }
            return try memory.withUnsafeBufferPointer(offset: UInt(packed >> 32), count: count) { Array($0) }
        }
    }

    func runCommand(stdin: [UInt8], limits: VerifierLimits) throws -> [UInt8] {
        guard shape == .wasiCommand else { throw VerifierError.trap("the module is not called as a WASI command") }
        guard stdin.count <= limits.maxInputBytes else {
            throw VerifierError.inputTooLarge(limit: limits.maxInputBytes, actual: stdin.count)
        }
        let io = WASIStreams(stdin: stdin, maxOutput: limits.maxOutputBytes)
        try withFreshInstance(limits: limits, imports: io.imports) { instance in
            guard let start = instance.exports[function: "_start"] else {
                throw VerifierError.trap("module does not export _start")
            }
            do {
                _ = try start()
            } catch let exit as ProcessExit where exit.code == 0 {
            }
        }
        return io.stdout
    }

    func close() {}

    private func withFreshInstance<T>(
        limits: VerifierLimits, imports: (Store) -> Imports, _ body: (Instance) throws -> T
    ) throws -> T {
        if Task.isCancelled { throw VerifierError.cancelled }
        let engine = Engine(configuration: EngineConfiguration(
            memoryBoundsChecking: reservesAddressSpace ? nil : .software, epochInterruption: true))
        let store = Store(engine: engine)
        let limiter = PageLimiter(maxBytes: limits.maxMemoryPages * 65536)
        store.resourceLimiter = limiter
        store.setEpochDeadline(ticksBeyondCurrent: 1)
        let deadline = Deadline(after: limits.deadline, ticker: engine.epochTicker)
        defer { deadline.cancel() }
        do {
            let instance = try module.instantiate(store: store, imports: imports(store))
            return try body(instance)
        } catch {
            if deadline.passed { throw VerifierError.deadlineExceeded }
            if limiter.refused { throw VerifierError.memoryLimitExceeded }
            if let error = error as? VerifierError { throw error }
            if let exit = error as? ProcessExit { throw VerifierError.trap("exited with status \(exit.code)") }
            throw VerifierError.trap(String(describing: error))
        }
    }
}

private final class PageLimiter: ResourceLimiter {
    let maxBytes: Int
    private let didRefuse = Atomic(false)
    var refused: Bool { didRefuse.load(ordering: .relaxed) }

    init(maxBytes: Int) { self.maxBytes = maxBytes }

    func limitMemoryGrowth(to desired: Int) throws -> Bool {
        guard desired <= maxBytes else {
            didRefuse.store(true, ordering: .relaxed)
            return false
        }
        return true
    }

    func limitTableGrowth(to desired: Int) throws -> Bool { true }
}

private let deadlineQueue = DispatchQueue(label: "nearai.verifier.deadline")

private final class Deadline {
    private final class Flag: Sendable {
        let value = Atomic(false)
    }
    private let fired = Flag()
    private let work: DispatchWorkItem
    var passed: Bool { fired.value.load(ordering: .acquiring) }

    init(after duration: Duration, ticker: EpochTicker) {
        let (seconds, attoseconds) = duration.components
        let nanoseconds = max(0, seconds) * 1_000_000_000 + attoseconds / 1_000_000_000
        work = DispatchWorkItem { [fired] in
            fired.value.store(true, ordering: .releasing)
            ticker.increment()
        }
        deadlineQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(nanoseconds)), execute: work)
    }

    func cancel() { work.cancel() }
}

private struct ProcessExit: Error {
    let code: UInt32
}

private final class WASIStreams {
    private static let success: UInt32 = 0
    private static let badDescriptor: UInt32 = 8
    private static let fault: UInt32 = 21
    private static let invalid: UInt32 = 28
    private static let maxIOVecs: UInt32 = 1024

    private var input: ArraySlice<UInt8>
    private let maxOutput: Int
    private(set) var stdout: [UInt8] = []

    init(stdin: [UInt8], maxOutput: Int) {
        input = stdin[...]
        self.maxOutput = maxOutput
    }

    func imports(_ store: Store) -> Imports {
        func define(_ name: String, _ parameters: [ValueType], _ results: [ValueType], _ body: @escaping ([Value], Memory) throws -> [Value]) -> (String, Function) {
            (name, Function(store: store, parameters: parameters, results: results) { caller, arguments in
                guard let memory = caller.instance?.exports[memory: "memory"] else {
                    throw VerifierError.trap("WASI call without an exported memory")
                }
                return try body(arguments, memory)
            })
        }
        func errno(_ value: UInt32) -> [Value] { [.i32(value)] }
        let functions = [
            define("fd_read", [.i32, .i32, .i32, .i32], [.i32]) { a, memory in
                guard a[0].i32 == 0 else { return errno(Self.badDescriptor) }
                guard a[2].i32 <= Self.maxIOVecs else { return errno(Self.invalid) }
                guard let vectors = try Self.iovecs(memory, a[1].i32, a[2].i32), Self.fits(memory, a[3].i32, 4) else {
                    return errno(Self.fault)
                }
                var total: UInt64 = 0
                for (pointer, length) in vectors {
                    let chunk = self.input.prefix(Int(length))
                    try memory.withUnsafeMutableBufferPointer(offset: UInt(pointer), count: chunk.count) {
                        $0.copyBytes(from: chunk)
                    }
                    self.input = self.input.dropFirst(chunk.count)
                    total += UInt64(chunk.count)
                }
                try Self.store(memory, a[3].i32, UInt32(total))
                return errno(Self.success)
            },
            define("fd_write", [.i32, .i32, .i32, .i32], [.i32]) { a, memory in
                let fd = a[0].i32
                guard fd == 1 || fd == 2 else { return errno(Self.badDescriptor) }
                guard a[2].i32 <= Self.maxIOVecs else { return errno(Self.invalid) }
                guard let vectors = try Self.iovecs(memory, a[1].i32, a[2].i32), Self.fits(memory, a[3].i32, 4) else {
                    return errno(Self.fault)
                }
                var total: UInt64 = 0
                for (pointer, length) in vectors {
                    total += UInt64(length)
                    // Accept and drop standard error.
                    guard fd == 1 else { continue }
                    guard self.stdout.count + Int(length) <= self.maxOutput else {
                        throw VerifierError.outputTooLarge(limit: self.maxOutput)
                    }
                    self.stdout += try memory.withUnsafeBufferPointer(offset: UInt(pointer), count: Int(length)) { Array($0) }
                }
                try Self.store(memory, a[3].i32, UInt32(min(total, UInt64(UInt32.max))))
                return errno(Self.success)
            },
            define("environ_sizes_get", [.i32, .i32], [.i32]) { a, memory in
                guard Self.fits(memory, a[0].i32, 4), Self.fits(memory, a[1].i32, 4) else { return errno(Self.fault) }
                try Self.store(memory, a[0].i32, 0)
                try Self.store(memory, a[1].i32, 0)
                return errno(Self.success)
            },
            define("environ_get", [.i32, .i32], [.i32]) { _, _ in errno(Self.success) },
            define("random_get", [.i32, .i32], [.i32]) { a, memory in
                guard Self.fits(memory, a[0].i32, a[1].i32) else { return errno(Self.fault) }
                var generator = SystemRandomNumberGenerator()
                try memory.withUnsafeMutableBufferPointer(offset: UInt(a[0].i32), count: Int(a[1].i32)) { buffer in
                    for index in buffer.indices { buffer[index] = generator.next() }
                }
                return errno(Self.success)
            },
            define("proc_exit", [.i32], []) { a, _ in throw ProcessExit(code: a[0].i32) },
        ]
        var imports = Imports()
        for (name, function) in functions {
            imports.define(module: "wasi_snapshot_preview1", name: name, function)
        }
        return imports
    }

    private static func fits(_ memory: Memory, _ offset: UInt32, _ count: UInt32) -> Bool {
        UInt64(offset) + UInt64(count) <= UInt64(memory.byteCount)
    }

    private static func load(_ memory: Memory, _ offset: UInt32) throws -> UInt32 {
        try memory.withUnsafeBufferPointer(offset: UInt(offset), count: 4) { bytes in
            bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }
    }

    private static func store(_ memory: Memory, _ offset: UInt32, _ value: UInt32) throws {
        try memory.withUnsafeMutableBufferPointer(offset: UInt(offset), count: 4) { bytes in
            for index in 0..<4 { bytes[index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
        }
    }

    private static func iovecs(_ memory: Memory, _ pointer: UInt32, _ count: UInt32) throws -> [(UInt32, UInt32)]? {
        guard UInt64(pointer) + UInt64(count) * 8 <= UInt64(memory.byteCount) else { return nil }
        var vectors: [(UInt32, UInt32)] = []
        for index in 0..<count {
            let entry = pointer + index * 8
            let vector = (try load(memory, entry), try load(memory, entry + 4))
            guard fits(memory, vector.0, vector.1) else { return nil }
            vectors.append(vector)
        }
        return vectors
    }
}
