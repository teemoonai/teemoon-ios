import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import Synchronization
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// near.ai's two verifier modules, loaded once from the SDK's bundled resources. The SDK refuses bytes that are not
/// the pinned SHA-256; that refusal is kept here, and every verdict that needs the modules then fails closed.
public final class NearAIModules: Sendable {
    public let snp: SNPTDXVerifier
    public let dcap: DCAPVerifier

    /// The SDK's phone limits (a 15 s deadline), so one stuck call cannot hold a place in the queue for upstream's two minutes.
    static let limits = VerifierLimits.mobile

    init() throws {
        snp = try SNPTDXVerifier(limits: Self.limits)
        dcap = try DCAPVerifier(limits: Self.limits)
    }

    /// Never retry a failed load into a pass: a module that failed its pin once is not trusted later in the process.
    public static let shared: Result<NearAIModules, ModuleLoadFailure> = {
        do { return .success(try NearAIModules()) } catch { return .failure(ModuleLoadFailure(reason: "\(error)")) }
    }()
}

/// Runs teemoon's own module calls on a queue of their own, off Swift's cooperative pool, so a pass with many legs
/// cannot starve streams and timers. Never call a module from the pool directly.
public final class NearAIWorker: Sendable {
    public static let shared = NearAIWorker()
    private let queue = OperationQueue()

    /// `atOnce`: as many as the SDK runs of its own (`VerifierCall`): more than cores are no faster, and each holds a module's memory.
    init(label: String = "ai.teemoon.nearai-verifier", atOnce: Int = 4) {
        queue.name = label
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = atOnce
    }

    /// `body` runs on the queue and reads `isCancelled` between module calls; the SDK's own `Task.isCancelled` check
    /// never sees the caller from here. A cancelled caller gets `cancelled()` at once, never the queue's answer and never
    /// a pass; a body the queue reaches after that never runs, and a running one stops at its next check. A module call
    /// already running is not interrupted: it holds its place until it returns or hits its deadline.
    public func run<T: Sendable>(cancelled: @escaping @Sendable () -> T,
                                 _ body: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) -> T) async -> T {
        let flag = CancelFlag()
        let answer = AnswerOnce<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
                answer.wait(continuation)
                queue.addOperation {
                    let value = flag.isSet ? cancelled() : body { flag.isSet }
                    // A caller that gave up while the body ran was already answered `cancelled()`: this is dropped.
                    answer.give(value)
                }
            }
        } onCancel: {
            flag.set()
            answer.give(cancelled())
        }
    }
}

/// One answer for one waiter, whichever of the queue and the cancel handler gives first; the other is dropped. The
/// cancel handler can run before the continuation exists, so an early answer waits for it.
final class AnswerOnce<T: Sendable>: Sendable {
    private enum State {
        case empty
        case waiting(CheckedContinuation<T, Never>)
        case given(T)
        case done
    }
    private let state = Mutex<State>(.empty)

    func wait(_ continuation: CheckedContinuation<T, Never>) {
        let early: T? = state.withLock { s in
            switch s {
            case .given(let value): s = .done; return value
            case .empty: s = .waiting(continuation); return nil
            case .waiting, .done: return nil
            }
        }
        if let early { continuation.resume(returning: early) }
    }

    func give(_ value: T) {
        let waiter: CheckedContinuation<T, Never>? = state.withLock { s in
            switch s {
            case .waiting(let continuation): s = .done; return continuation
            case .empty: s = .given(value); return nil
            case .given, .done: return nil
            }
        }
        waiter?.resume(returning: value)
    }
}

/// Set once, from any thread.
final class CancelFlag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .acquiring) }
    func set() { value.store(true, ordering: .releasing) }
}

/// The modules did not load: missing from the bundle, or not the pinned bytes.
public struct ModuleLoadFailure: Error, Sendable, Equatable, CustomStringConvertible {
    public let reason: String
    public init(reason: String) { self.reason = reason }
    public var description: String { "\(Self.prefix)\(reason)" }

    static let prefix = "near.ai's verifier modules did not load: "
    /// A reason carried as text names a load failure. It sticks until the app restarts: re-verifying cannot help.
    public static func names(_ text: String) -> Bool { text.contains(prefix) }
}

func lowerHex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    let digits = Array("0123456789abcdef".utf8)
    var out = [UInt8]()
    for byte in bytes {
        out.append(digits[Int(byte >> 4)])
        out.append(digits[Int(byte & 15)])
    }
    return String(decoding: out, as: UTF8.self)
}

func bytes(ofHex text: String) -> Data? {
    let chars = Array(text.utf8)
    guard chars.count % 2 == 0 else { return nil }
    func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: c - 48
        case 97...102: c - 87
        case 65...70: c - 55
        default: nil
        }
    }
    var out = Data(capacity: chars.count / 2)
    for i in stride(from: 0, to: chars.count, by: 2) {
        guard let high = nibble(chars[i]), let low = nibble(chars[i + 1]) else { return nil }
        out.append(high << 4 | low)
    }
    return out
}

func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
