import Foundation
import Synchronization

/// What near.ai's SDK last said of each piece of evidence that is checked by itself, and of near.ai's two answers, for the trust
/// page. In memory. A check that passes takes its entry away. Display only: nothing that decides a send may read it.
public final class NearFailureLog: Sendable {
    public enum Subject: Hashable, Sendable {
        /// near.ai's address, and the model whose list was asked for.
        case gateway(URL), list(URL, model: String)
        /// An Intel quote or an AMD attestation, as served.
        case evidence(Data)
        /// GPU evidence, as served.
        case gpu(String)
        /// The host teemoon's TLS probe asked.
        case probe(String)
    }

    private struct Noted { var failures: [NearFailure]; var notices: [String]; var at: Int }
    private struct State { var noted: [Subject: Noted] = [:]; var clock = 0 }
    private let state = Mutex(State())
    /// Eight machines, their GPUs and a gateway, for a dozen fetches.
    static let limit = 256

    public init() {}

    public func failures(_ subject: Subject) -> [NearFailure] { state.withLock { $0.noted[subject]?.failures ?? [] } }
    /// Intel's notices on a quote that passed.
    public func notices(_ subject: Subject) -> [String] { state.withLock { $0.noted[subject]?.notices ?? [] } }

    public func note(_ subject: Subject, _ failures: [NearFailure], notices: [String] = []) {
        state.withLock { state in
            guard !failures.isEmpty || !notices.isEmpty else { state.noted[subject] = nil; return }
            state.clock += 1
            state.noted[subject] = Noted(failures: failures, notices: notices, at: state.clock)
            if state.noted.count > Self.limit, let oldest = state.noted.min(by: { $0.value.at < $1.value.at })?.key { state.noted[oldest] = nil }
        }
    }
}
