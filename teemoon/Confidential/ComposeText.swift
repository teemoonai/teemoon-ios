//
//  ComposeText.swift
//  teemoon
//
//  The app's door to a Compose file: `ComposeFile` reads it as Docker Compose does or not at all, and here is what teemoon asks of
//  every file besides. A file that isn't read is no evidence for anything: whoever shows something for a missing service, image or
//  path asks `refusal` first, and says "couldn't check". Android has the same rules and words (`tools/compose-trial/RULES.md`).
//

import Foundation

enum ComposeText {
    /// Why `compose`, raw YAML or the dstack manifest that carries it, is not read; nil when it is.
    static func refusal(_ compose: String) -> String? { if case .failure(let unread) = read(compose) { unread.why } else { nil } }

    /// The file as Docker Compose reads it; nil when it isn't read.
    static func file(_ compose: String) -> ComposeFile? { try? read(compose).get() }

    /// Asked on every redraw of the trust rows; a pure function of its text. Never keyed by `String`: Swift calls two texts
    /// equal that differ in how an accent is written.
    private static let answers = LastAnswers<ExactText, Result<ComposeFile, ComposeUnread>>(capacity: 16)

    private static func read(_ compose: String) -> Result<ComposeFile, ComposeUnread> {
        answers.answer(for: ExactText(compose)) {
            do {
                let file = try ComposeFile(carried(compose))
                try check(file)
                return .success(file)
            } catch { return .failure(error as? ComposeUnread ?? ComposeUnread("\(error)")) }
        }
    }

    /// The Compose text in the dstack manifest that carries it; any other text is one itself. A text that begins as a JSON object is read
    /// as strict JSON or not at all (`StrictJSON`).
    static func carried(_ input: String) throws -> String {
        let manifest: StrictJSON?
        do { manifest = try StrictJSON.manifest(input) } catch { throw ComposeUnread("a manifest that isn't plain JSON") }
        guard let manifest, let compose = manifest["docker_compose_file"]?.text else { return input }
        // Under any other runner the file says nothing about what runs.
        if let runner = manifest["runner"], runner.text?.isExactly("docker-compose") != true { throw ComposeUnread("a manifest that Docker Compose doesn't run") }
        // Its own reader takes one at a file's start; Docker is handed this text as it is.
        if compose.unicodeScalars.contains("\u{FEFF}") { throw ComposeUnread("a byte order mark inside the text") }
        return compose
    }

    /// More of them than any machine runs is a file made to keep the phone busy.
    private static let maxServices = 256

    /// Every service names the image it runs, and "built here" is true of it.
    private static func check(_ file: ComposeFile) throws {
        if file.services.count > maxServices { throw ComposeUnread("more services than teemoon reads") }
        let built = Set(file.services.filter(\.isBuilt).compactMap(\.image?.text))
        for service in file.services {
            guard let said = service.image else {
                throw ComposeUnread(service.isBuilt ? "a service that is built here and has no name for its image: \(service.name)" : "a service with no image: \(service.name)")
            }
            guard let image = said.text, !image.isEmpty, !image.utf8.contains(where: { " \n\"'".utf8.contains($0) }) else {
                throw ComposeUnread("an image in a form that isn't read: \(service.name)")
            }
            // "Built here" is said of the build's name (`EnclaveGrouping.localEngineEntry`): Docker must not fetch that name from a registry instead.
            let pull = service.pullPolicy.map { $0.text ?? "?" }
            if service.isBuilt ? ![nil, "never", "build"].contains(pull) : built.contains(image) && pull != "never" {
                throw ComposeUnread("an image that is built here and may be pulled: \(service.name)")
            }
        }
    }
}
