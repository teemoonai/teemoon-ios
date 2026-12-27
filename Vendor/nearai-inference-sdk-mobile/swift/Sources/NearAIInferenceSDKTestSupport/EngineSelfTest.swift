import Foundation
import NearAIInferenceSDK
import NearAIVerifier
@_spi(EngineSelfTest) import NearAIVerifier

/// Shows on a device that the engine gives the pinned replies.
public enum EngineSelfTest {
    public struct Vector: Sendable, Equatable {
        public let name: String
        public let module: VerifierModule
        public let accepts: Bool
        public let requestSHA256: String
        public let replySHA256: String
    }

    public struct Outcome: Sendable, CustomStringConvertible {
        public let vector: Vector
        public let reproduced: Bool
        public let failure: (any Error)?
        public var description: String {
            "\(vector.name): \(reproduced ? "reproduced" : failure.map { "\($0)" } ?? "another reply")"
        }
    }

    public static let vectors: [Vector] = [
        Vector(name: "verify-turin-embedded.snp", module: .snpTDXVerifier, accepts: true,
               requestSHA256: "e35267577dc5d2451fc260ab3cda7c4ddfc35211f64ef4b496c967de2ffe8f1d",
               replySHA256: "488a22c902fe74c5f837fb8baf9c4f00bb5e5116d5d3f61f3d6b61d910b61b1b"),
        Vector(name: "verify-turin-tampered.snp", module: .snpTDXVerifier, accepts: false,
               requestSHA256: "60f75314fcab903ee5008cedd9fbd458be6e4079ba2e5818406d75e2a64faa73",
               replySHA256: "c7c1eba90cbc04f58212e5bd47063582f51428024983520bef28028c638290b7"),
        Vector(name: "deploy-v2.snp", module: .snpTDXVerifier, accepts: true,
               requestSHA256: "88011fe3c78de7085791881f0b064c14736cd26eb25d2211b0a36790045eb6ad",
               replySHA256: "5cfba7db0c0b417bcd25e6b580f8ff40731b0987ad676d7b8816c4ef67e41e93"),
        Vector(name: "deploy-v2-tampered.snp", module: .snpTDXVerifier, accepts: false,
               requestSHA256: "e704e638337b04985937490151e3e181d53f14a69d55658ee4ad663ae9073bee",
               replySHA256: "0a1b4bd8ace10ccdf4c0556e6a6a782cafc1092d2197321a22523cd0fb6722d6"),
        Vector(name: "verify.dcap", module: .dcap, accepts: true,
               requestSHA256: "dd7abc026c6501c9a8d4758da73b738c9c75e9fde5c6a919c8eff5474287968a",
               replySHA256: "1460b78ed91fac078202c14a22fdb93e7bb870926ed141a6c7a0a2f065f3a6c9"),
        Vector(name: "verify-tampered.dcap", module: .dcap, accepts: false,
               requestSHA256: "92b3c0a846a09f60943f2f60ba67c1bfc589d428f9d5fa972f62b5100a5f9afa",
               replySHA256: "c91c28a0d65b3fe3f91e6f0528b85ea19b8152be584d934045a3dbfd9b516188"),
    ]

    public static func request(_ vector: Vector) -> Data? {
        guard let url = Bundle.module.url(forResource: vector.name, withExtension: "json", subdirectory: "self-test") else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Blocking. A debug build takes seconds for each vector.
    public static func run(limits: VerifierLimits = .init()) -> [Outcome] {
        vectors.map { vector in
            guard let request = request(vector) else {
                return Outcome(vector: vector, reproduced: false, failure: MissingRequest(name: vector.name))
            }
            do {
                return Outcome(
                    vector: vector,
                    reproduced: try vector.module.engineReproduces(
                        request: request, requestSHA256: vector.requestSHA256, replySHA256: vector.replySHA256, limits: limits),
                    failure: nil)
            } catch {
                return Outcome(vector: vector, reproduced: false, failure: error)
            }
        }
    }

    public struct MissingRequest: Error, Sendable, Equatable {
        public let name: String
    }
}
