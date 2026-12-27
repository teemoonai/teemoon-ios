//
//  PlaintextExposure.swift
//  teemoon
//
//  Identifies which images in the model enclave's compose ever see the user's
//  message *decrypted* — the confidentiality question, distinct from the
//  integrity question (is all the code published) that provenance answers.
//
//  There is no attested "sees plaintext" field, so this reads it off the
//  compose the model quote measured, using two grounded signals:
//    • the E2EE / OHTTP terminator — the service that decrypts the request
//      sealed to the model key, identified by `OHTTP_ENABLED` / `TLS_CERT_PATH`.
//    • the model server — the service that runs the model over plaintext
//      tokens, identified by the inference-engine launch command
//      (`--model-path` / `launch_server`).
//  Everything else (gateway relay, ingress, telemetry sidecars) only ever
//  handles ciphertext or content-free metrics and is deliberately NOT named.
//
//  Fail-soft: if the compose can't be parsed into these roles, callers fall
//  back to honest generic copy rather than naming the wrong images. Pure and
//  testable.
//

import Foundation

struct PlaintextExposure: Equatable, Sendable {
    enum Role: String, Equatable, Sendable {
        case e2eeTerminator
        case modelServer
        /// Short human phrase for what this component does with plaintext.
        var whatItDoes: String {
            switch self {
            case .e2eeTerminator: return "decrypts the request sealed to the model key"
            case .modelServer:    return "runs the model over your plaintext tokens"
            }
        }
        /// Capsule label for the known-code list — working-as-intended, not a
        /// warning: these images seeing your message is the design.
        var capsule: String {
            switch self {
            case .e2eeTerminator: return "decrypts your request"
            case .modelServer:    return "runs the model"
            }
        }
    }

    struct Toucher: Equatable, Sendable {
        let image: String   // short image name, e.g. "vllm-proxy-rs"
        let role: Role
    }

    /// Plaintext access *by capability* rather than by role: images whose
    /// attested privileges could reach the touchers' plaintext even though
    /// they never handle the data path. The scope rule of the audits repo,
    /// derived live from the same composes the hardware attests.
    enum Capability: String, Equatable, Sendable {
        /// Control of the machine — a docker socket (any mount mode: the API is
        /// full-duplex over an :ro socket), its processes, any place of its disk,
        /// `privileged`. Could read plaintext straight out of process memory.
        /// The words are DRAFT (2026-12-24: the machine's files).
        case processAccess
        /// dstack's socket, or tappd's, its older name: the hardware signs a proof
        /// over any data the caller chooses, and dstack hands out the keys it
        /// derives for this enclave. With both, a program could vouch for a key
        /// that is not the model's. DRAFT words (2026-12-24).
        case proofAccess
        /// Elevated device privileges — `cap_add: SYS_ADMIN` on a GPU's service,
        /// or the nvidia runtime with GPU device reservations (the
        /// dcgm-exporter shape). Not on the data path and no container
        /// control, but real kernel/device-level privilege inside the
        /// enclave — which is exactly why it must carry a tag rather than
        /// read as "safe to ignore".
        case devicePrivilege
        /// Container-log mounts — sees whatever the plaintext handlers choose
        /// to log (content-free at the audited flags; that flag posture is
        /// exactly what makes this capability benign).
        case logAccess

        var capsule: String {
            switch self {
            case .processAccess:   return "can reach enclave processes"
            case .proofAccess:     return "can ask for hardware proofs"
            case .devicePrivilege: return "GPU-privileged"
            case .logAccess:       return "reads container logs"
            }
        }
        var whatItDoes: String {
            switch self {
            case .processAccess:
                return "holds privileges (the docker socket, the host’s files or processes, or leave to read other processes) that could reach plaintext in process memory — control-plane by design, and why it's in audit scope"
            case .proofAccess:
                return "holds dstack's socket — it can have the hardware sign a proof over data of its choice, and ask for this enclave's keys, which is why it's in audit scope"
            case .devicePrivilege:
                return "runs with SYS_ADMIN and GPU device access to scrape hardware metrics — an elevated privilege, which is why it's in audit scope"
            case .logAccess:
                return "tails other containers' logs — sees whatever the plaintext handlers log (content-free at the attested flags)"
            }
        }
    }

    struct Accessor: Equatable, Sendable {
        let image: String   // short image name, e.g. "compose-manager"
        let capability: Capability
    }

    /// The images that ever see plaintext, terminator first. Empty when the
    /// compose didn't yield a confident answer.
    let touchers: [Toucher]

    /// Capability-based accessors from BOTH attested documents (the harness
    /// carries most of them: deployer, watchdog, telemetry). Independent of
    /// `touchers` — an image is never listed in both.
    let accessors: [Accessor]

    /// False when a program that decrypts messages names an address that isn't read, or that is no service of the file: what is there sees them
    /// too, and is not among `touchers`.
    let isWhole: Bool

    init(touchers: [Toucher], accessors: [Accessor] = [], isWhole: Bool = true) {
        self.touchers = touchers
        self.accessors = accessors
        self.isWhole = isWhole
    }

    /// The role of the named image, matched on the short image name — so
    /// "nearaidev/vllm-proxy-rs@sha256:…" (a provenance ref) matches the
    /// toucher "vllm-proxy-rs" (parsed from the compose). nil = this image
    /// was not identified as seeing plaintext.
    func role(forImage name: String) -> Role? {
        touchers.first { $0.image == Self.shortName(name) }?.role
    }

    /// The capability of the named image, matched like `role(forImage:)`.
    /// nil = no attested privilege that reaches plaintext (or unanalyzed).
    func capability(forImage name: String) -> Capability? {
        accessors.first { $0.image == Self.shortName(name) }?.capability
    }

    private static func shortName(_ name: String) -> String {
        var short = name.split(separator: "/").last.map(String.init) ?? name
        if let at = short.firstIndex(of: "@") { short = String(short[..<at]) }
        if let colon = short.firstIndex(of: ":") { short = String(short[..<colon]) }
        return short
    }

    /// The one caption under the model-enclave group's image list. It states
    /// the counterpart of the role tags *positively* when the toucher set is
    /// known — and MUST flip to "nothing is tagged…" when it's empty.
    ///
    /// INVARIANT: absence-of-badge must never
    /// read as "safe". An untagged image is only known-ciphertext-only when
    /// the analysis actually produced the toucher set; an empty set is an
    /// analysis gap, not an all-clear.
    var groupCaption: String {
        if !isWhole {
            // DRAFT (2026-12-24)
            return "couldn't determine every image that sees your message — a program that decrypts it sends it to an address teemoon can't match to one of these images. an image without a tag may see it too: that's an analysis gap, not an all-clear."
        }
        if touchers.isEmpty {
            return "nothing is tagged, which isn't an all-clear. teemoon couldn't tell from the attested compose which images see your plaintext."
        }
        return "images without a tag only handle encrypted data or content-free telemetry, per the attested compose."
    }

    /// Analyzes plaintext exposure across the two attested documents.
    ///
    /// In production the engine and proxy live in the **inner** model-layer
    /// compose (the YAML compose-manager fetches at the attested commit, whose
    /// SHA256 matches the attested `file_sha256`) — the outer measured
    /// `app_compose` is the management harness only and carries NO toucher
    /// signals (verified live against glm-5-2.completions.near.ai,
    /// 2026-07-18). So the inner document is authoritative when it yields an
    /// answer; the outer manifest remains a fallback for older deployments
    /// that inlined the engine services there.
    ///
    /// `innerIsCut`: the inner text is what `cut` left of a longer one. Other models' proxies stay in it and their engines are gone, so an
    /// address may name nothing there; it was cut only because every address of the whole file named one of its services.
    static func analyze(innerComposeYAML inner: String?,
                        outerComposeYAML outer: String?, innerIsCut: Bool = false) -> PlaintextExposure {
        lastAnalyses.answer(for: [ExactText(inner), ExactText(outer), ExactText(innerIsCut ? "cut" : nil)]) {
            analyzeUncached(innerComposeYAML: inner, outerComposeYAML: outer, innerIsCut: innerIsCut)
        }
    }

    /// : near.ai's title block asks for this on every chat redraw, and the scan took about 45 ms a pass on the
    /// simulator: a send's glide stalled 150-270 ms on near.ai. A pure function of its two strings, so the answer for
    /// the same strings (compared byte for byte) is kept. What is checked, and how, is unchanged.
    static let lastAnalyses = LastAnswers<[ExactText], PlaintextExposure>()

    private static func analyzeUncached(innerComposeYAML inner: String?,
                                        outerComposeYAML outer: String?, innerIsCut: Bool) -> PlaintextExposure {
        // A file that isn't read leaves the whole answer open, the other file's half included: beside a toucher set, no tag
        // says "handles encrypted data only".
        if [inner, outer].contains(where: { $0.flatMap(ComposeText.refusal) != nil }) { return PlaintextExposure(touchers: []) }
        // Capability accessors live mostly in the OUTER harness (deployer,
        // watchdog, telemetry), touchers in the inner stack — so accessors are
        // the union of BOTH documents, while touchers keep inner-first
        // precedence (the outer is a fallback for legacy inlined deployments).
        let first = inner.flatMap(ComposeText.file), second = outer.flatMap(ComposeText.file)
        let sees = first?.exposure.touchers.isEmpty == false ? first : second
        let touchers = sees?.exposure.touchers ?? [], isWhole = sees?.exposure.isWhole ?? true
        var seen = Set(touchers.map(\.image))
        return PlaintextExposure(touchers: touchers, accessors: [first, second].compactMap { $0 }.flatMap(\.accessors).filter { seen.insert($0.image).inserted },
                                 isWhole: isWhole || innerIsCut && first?.exposure.touchers.isEmpty == false)
    }

    /// The images whose attested privileges could reach plaintext: none for a file that isn't read.
    static func accessors(inComposeYAML yaml: String) -> [Accessor] { ComposeText.file(yaml)?.accessors ?? [] }

    /// Who sees plaintext in one file; nobody named, never a guess, when it isn't read.
    static func analyze(modelComposeYAML yaml: String) -> PlaintextExposure { ComposeText.file(yaml)?.exposure ?? PlaintextExposure(touchers: []) }

    /// A COMBINED multi-model node's compose scoped to the REQUESTED model: the lines of other vendors' model servers are taken out.
    /// Left standing: the requested model's server plus ALL shared infrastructure (E2EE proxy, compose-manager, telemetry, mesh), so
    /// the plaintext tiers and the image list reflect only the model you're talking to — the co-located servers never receive your
    /// plaintext (the proxy routes by `model`). A single-model compose, a nil request, or no other-model server → returned unchanged.
    /// A server that could see more than its own model's messages stays, whatever model it names (`reachesOthers`).
    /// Nothing is taken out unless a server that stays says it serves the requested model: its own engine could be the one under a name
    /// the vendor table doesn't know. Nor when an address of a proxy isn't read or names no service: any server could be behind it.
    /// So is a file that isn't read, for whoever reads it next to see that, and one whose cut is not exactly the file less those services.
    static func scoped(_ manifest: String, toModel requested: String?) -> String { cut(manifest, toModel: requested).text }

    /// `scoped`, and whether a service was taken out: `analyze` has to know (`innerIsCut`).
    static func cut(_ manifest: String, toModel requested: String?) -> (text: String, isCut: Bool) {
        guard let requested, !requested.isEmpty, let file = ComposeText.file(manifest), let compose = try? ComposeText.carried(manifest) else { return (manifest, false) }
        let backends = file.backends
        func isOther(_ service: ComposeFile.Service) -> Bool {
            service.isModelServer && !file.reachesOthers(service) && service.servedModel.map { NearAIModelCatalog.differentVendor($0, requested) } == true
        }
        guard backends.isWhole, file.services.contains(where: isOther),
              file.services.indices.contains(where: { let s = file.services[$0]; return !isOther(s) && (s.isModelServer || backends.services.contains($0)) && s.serves(requested) }),
              let cut = file.text(without: isOther), let left = ComposeText.file(cut),
              left.services.allSatisfy({ file.service($0.name) != nil }), file.services.allSatisfy({ isOther($0) || left.service($0.name) != nil }) else { return (compose, false) }
        return (cut, true)
    }
}

// MARK: - What a file says of it

extension ComposeFile {
    /// The images that see plaintext, terminator first, replicas once, and whether that is all of them.
    ///
    /// The terminators name the containers they hand decrypted plaintext to. That is a stronger signal than matching engine image
    /// names, and the only one that catches an engine which is neither vLLM nor sglang: production `small-models.yaml` runs
    /// `model-privacy-filter`, an in-enclave build `FROM pytorch/pytorch:…` over a FastAPI server. Every image-shaped heuristic
    /// missed it, so it rendered untagged — under a group caption that says untagged images only handle encrypted data.
    var exposure: PlaintextExposure {
        let backends = backends
        var out: [PlaintextExposure.Toucher] = []
        for (i, s) in services.enumerated() {
            guard let image = s.shortImage, let role: PlaintextExposure.Role = s.isTerminator ? .e2eeTerminator : s.isModelServer || backends.services.contains(i) ? .modelServer : nil else { continue }
            let toucher = PlaintextExposure.Toucher(image: image, role: role)
            if !out.contains(toucher) { out.append(toucher) }
        }
        return PlaintextExposure(touchers: out.filter { $0.role == .e2eeTerminator } + out.filter { $0.role != .e2eeTerminator }, isWhole: backends.isWhole)
    }

    /// The services the terminators hand messages to, by their place in the file; `isWhole`: every address was read, and is one of the file's.
    struct Backends { var services: Set<Int> = [], isWhole = true }
    var backends: Backends {
        var out = Backends()
        for (i, s) in services.enumerated() where s.isTerminator {
            for host in s.backendHosts {
                let found = host.map { answering($0, asker: i) } ?? Backends(isWhole: false)
                out.services.formUnion(found.services)
                if !found.isWhole { out.isWhole = false }
            }
        }
        return out
    }

    /// Who answers the service `asker` at `host`, as Docker has it: its own list of addresses first (`extra_hosts`), then itself and what shares its
    /// network (a loopback address), then the services with that name, `container_name`, `hostname` or alias, or linked under it. More than one may
    /// answer; all of them count. Not whole when none does, or when one the file doesn't show may.
    private func answering(_ host: String, asker: Int) -> Backends {
        func isHost(_ name: String?) -> Bool { name?.lowercased().isExactly(host) == true }
        func names(_ s: Service) -> [Said] { [Said(raw: s.name, text: s.name)] + [s.containerName, s.hostname].compactMap { $0 } + s.networks.flatMap(\.aliases) }
        let home = network(of: asker)
        let shared = Backends(services: Set(services.indices.filter { $0 != asker && home != nil && network(of: $0) == home }),
                              isWhole: home != nil && !services.contains { $0.networkMode != nil && $0.networkMode?.text == nil })
        let askers = Set([asker, home].compactMap { $0 }).sorted().map { services[$0] }
        let named = Set(services.indices.filter { names(services[$0]).contains { isHost($0.text) } })
        let addresses = askers.flatMap(\.hosts).filter { isHost($0.name) }.map(\.address.text)
        if !addresses.isEmpty {
            if addresses.allSatisfy({ $0.map(ChatPath.isLoopback) == true }) { return shared }
            // The machine's own network, where near.ai's engines of that name listen.
            let isMachines = addresses.allSatisfy { $0 == "host-gateway" } && !named.isEmpty && named.allSatisfy { services[$0].networkMode?.text == "host" }
            return Backends(services: named, isWhole: isMachines)
        }
        if ChatPath.isLoopback(host) { return shared }
        let links = askers.flatMap(\.links).map { link in link.text.map { $0.cut(at: ":") ?? ($0, $0) } }
        let linked = links.compactMap { $0 }.filter { isHost($0.after) }.map { link in
            services.indices.filter { services[$0].name.isExactly(link.before) || services[$0].containerName?.text?.isExactly(link.before) == true }
        }
        return Backends(services: named.union(linked.joined()),
                        isWhole: home != nil && !(named.isEmpty && linked.isEmpty) && !linked.contains(where: \.isEmpty) && !links.contains { $0 == nil }
                            && !services.contains { names($0).contains { $0.text == nil } })
    }

    /// The services that share a network, processes or memory (`network_mode`, `pid`, `ipc`) with another one or with the machine:
    /// each can listen to, read or stop the others there, whichever of them named the other.
    var sharers: Set<String> {
        var out: Set<String> = []
        for kind in [\ComposeFile.Service.networkMode, \.pid, \.ipc] {
            for s in services {
                switch s[keyPath: kind].map({ $0.text ?? "host" }) {
                case nil, "", "bridge", "none", "default", "private", "shareable": continue
                case let mode?:
                    out.insert(s.name)
                    let other = mode.cut(at: ":")?.after
                    for o in services where other.map({ o.name.isExactly($0) || o.containerName?.text?.isExactly($0) == true }) == true { out.insert(o.name) }
                }
            }
        }
        return out
    }

    /// Each service's own privileges, and what it shares.
    var capabilities: [String: PlaintextExposure.Capability] {
        let sharers = sharers
        return services.reduce(into: [:]) { $0[$1.name] = capability($1, sharers) }
    }
    private func capability(_ service: Service, _ sharers: Set<String>) -> PlaintextExposure.Capability? {
        sharers.contains(service.name) ? .processAccess : capability(service)
    }

    /// Severity-ordered: control of the machine subsumes the rest (compose-manager holds the docker socket, dstack's and SYS_ADMIN), and dstack's
    /// socket outranks a device privilege and a mount of the logs. What it shares with another service is `sharers`' to say. A value that isn't
    /// known is the strongest it can be.
    ///  - control: the docker socket (in any mode: the API is full-duplex over an :ro socket), the machine's processes or devices, any place of its
    ///    disk that has no reason to be left out (`places`), `privileged`, SYS_ADMIN away from a GPU, or a right that reaches other processes, the
    ///    kernel or the network;
    ///  - proof: dstack's socket;
    ///  - device: SYS_ADMIN or devices with the nvidia runtime (the dcgm-exporter shape);
    ///  - logs: the containers' log directory or the journal.
    private func capability(_ s: Service) -> PlaintextExposure.Capability? {
        let places = machinePlaces(s).map(Self.holding), hasGPU = s.runtime.map { $0.text ?? "nvidia" } == "nvidia"
        if s.says("docker.sock") || s.pid.map({ $0.text ?? "host" }) == "host" || places.contains(.processAccess) || s.isPrivileged
            || s.capabilities.contains(where: Service.reaches) || s.devices.contains(where: Service.mayBeADisk) || s.says("sys_admin") && !hasGPU { return .processAccess }
        if s.says("dstack.sock", "tappd.sock") || places.contains(.proofAccess) { return .proofAccess }
        if s.says("sys_admin") || hasGPU && s.hasDevices { return .devicePrivilege }
        return s.says("/var/lib/docker/containers", "/run/log/journal") || places.contains(.logAccess) ? .logAccess : nil
    }

    /// Whether it could see another model's messages: it ends the encryption, or holds more than the GPU every engine has.
    func reachesOthers(_ service: Service) -> Bool {
        service.isTerminator || service.says("sys_admin") || ![nil, .devicePrivilege].contains(capability(service))
    }

    /// The places of the machine that are less than control of it, each with what holding it is. Any other place is control, whatever it is called:
    /// the list of dangerous ones could never be whole (`/run/containerd`, `/etc`, `/root`, `/usr/bin`, `/lib/modules`, `/boot`, `/mnt`).
    private static let places: [([Substring], PlaintextExposure.Capability)] = [
        // What the containers print, and no other file of theirs; the same for the machine's journal.
        ("var/lib/docker/containers", .logAccess), ("run/log/journal", .logAccess), ("var/log/journal", .logAccess),
        // dstack's socket, which has a tag of its own.
        ("var/run/dstack.sock", .proofAccess), ("run/dstack.sock", .proofAccess), ("var/run/tappd.sock", .proofAccess), ("run/tappd.sock", .proofAccess),
        // near.ai's folder for that socket passed on: a program of its own puts it there and nothing else.
        ("var/run/sage-dstack", .proofAccess),
    ].map { ($0.split(separator: "/"), $1) }

    /// What holding `source`, a place of the machine, is. One that isn't known, or that isn't written from the root, may be any.
    private static func holding(_ source: Said) -> PlaintextExposure.Capability {
        guard let text = source.text, text.utf8.first == UInt8(ascii: "/") else { return .processAccess }
        var at: [[UInt8]] = []
        for step in text.utf8.split(separator: UInt8(ascii: "/")).map(Array.init) where step != Array(".".utf8) {
            if step == Array("..".utf8) { _ = at.popLast() } else { at.append(step) }
        }
        return places.first { place, _ in at.starts(with: place.map { Array($0.utf8) }) }?.1 ?? .processAccess
    }

    /// The images whose attested privileges could reach plaintext, the strongest first.
    var accessors: [PlaintextExposure.Accessor] {
        let sharers = sharers
        var out: [PlaintextExposure.Accessor] = []
        for s in services {
            guard let image = s.shortImage, let capability = capability(s, sharers), !out.contains(where: { $0.image == image }) else { continue }
            out.append(PlaintextExposure.Accessor(image: image, capability: capability))
        }
        return [PlaintextExposure.Capability.processAccess, .proofAccess, .devicePrivilege, .logAccess].flatMap { c in out.filter { $0.capability == c } }
    }
}

extension ComposeFile.Service {
    var shortImage: String? { image?.text.flatMap(ImageName.init)?.short }
    var isTerminator: Bool { says("ohttp_enabled", "tls_cert") }

    /// Signal drift (verified live): SGLang engines use `launch_server` or `sglang serve … --model-path …`; vLLM engines (gemma-4,
    /// gpt-oss, Qwen3-VL) use `vllm serve <repo>` or a bare positional under the `vllm/vllm-openai` entrypoint. So the engine IMAGES count too.
    var isModelServer: Bool { says("launch_server", "--model-path", "vllm serve", "vllm/vllm-openai", "lmsysorg/sglang") }

    /// Reads other processes, loads a kernel module, opens any file; runs a program in the kernel, watches it, reaches its ports, or changes the network.
    fileprivate static func reaches(_ capability: Said) -> Bool {
        guard let name = capability.text?.uppercased() else { return true }
        return ["ALL", "SYS_PTRACE", "SYS_MODULE", "DAC_READ_SEARCH", "BPF", "PERFMON", "SYS_RAWIO", "NET_ADMIN"].contains(name.hasPrefix("CAP_") ? String(name.dropFirst(4)) : name)
    }
    /// Every device of the machine but those a GPU, an attestation or a private mount needs.
    fileprivate static func mayBeADisk(_ device: Said) -> Bool {
        guard let text = device.text, text.hasPrefix("/") else { return device.text?.contains("=") != true }   // `nvidia.com/gpu=all`
        let name = (text.cut(at: ":")?.before ?? text).dropFirst("/dev/".count)
        return !text.hasPrefix("/dev/") || name.contains("..")
            || !["nvidia", "dri/", "kfd", "infiniband/", "tdx_guest", "tdx-guest", "sev-guest", "fuse", "net/tun"].contains(where: name.hasPrefix)
    }

    /// The hosts of `VLLM_BASE_URL` / `VLLM_BACKEND_URLS` (comma-separated `http://<service>:<port>`): the data path as the component that holds the
    /// plaintext states it. A nil is one that isn't read.
    fileprivate var backendHosts: [String?] {
        ["VLLM_BASE_URL", "VLLM_BACKEND_URLS"].compactMap(variable).flatMap { said -> [String?] in
            guard let text = said?.text else { return [nil] }
            return text.split(separator: ",", omittingEmptySubsequences: false).map { url in
                let address = url.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                return ChatPath.host(ofURL: address.contains("://") ? address : "http://" + address)
            }
        } + (hasEnvFile ? [nil] : [])
    }

    /// Under any of its names (a server may have several, and one per adapter: `--lora-paths name=place`), or by its label.
    fileprivate func serves(_ model: String) -> Bool {
        flags.contains { ($0.cut(at: "=")?.before ?? $0).caseInsensitiveCompare(model) == .orderedSame } || servedModel?.caseInsensitiveCompare(model) == .orderedSame
    }

    /// The model id a model server serves: its name for it, then the weights repo (its vendor matches the served id), then the label
    /// servers carry whose model is a bare positional. nil for shared infrastructure.
    var servedModel: String? {
        let flags = flags
        return Self.value(of: "--served-model-name", in: flags) ?? Self.value(of: "--model-path", in: flags) ?? labels.first { $0.name == "nearai.otel.model" }?.value?.text
    }
}
