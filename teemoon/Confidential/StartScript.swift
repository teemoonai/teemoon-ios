//
//  StartScript.swift
//  teemoon
//
//  Whether a dstack manifest (`app_compose`) runs something of its own before Docker Compose does. The image list is read
//  from the manifest's Compose file alone, so a script beside that file could start a container the list doesn't name, or
//  change the file. The script is part of the measured manifest, so its text is attested; teemoon doesn't read what it
//  does, and says so where the list stands.
//
//  Information only: never let a verdict, a colour, the send gate or a cache key read it.
//
//  dstack's fields that run text (its public source, `AppCompose` and `app-compose.sh`, 2026-12-23): `pre_launch_script`,
//  sourced just before Compose starts, and `init_script`, one or several, run at boot. `bash_script` runs only in place of
//  Compose, and `ComposeText` refuses such a manifest whole.
//

import Foundation

enum StartScript {
    private static let fields = ["pre_launch_script", "init_script"]

    /// `manifest` has a start script that isn't blank. A raw Compose file has none.
    static func runs(in manifest: String?) -> Bool {
        guard let manifest else { return false }
        return answers.answer(for: ExactText(manifest)) { read(manifest) }
    }

    /// Asked on every redraw of the trust rows; a pure function of its text.
    private static let answers = LastAnswers<ExactText, Bool>()

    private static func read(_ manifest: String) -> Bool {
        var scalars = Substring(manifest).unicodeScalars
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        let text = String(scalars.drop { $0.properties.isWhitespace })
        guard text.unicodeScalars.first == "{" else { return false }
        // Names as they are after JSON's escapes, read naively: a name counted once too often only adds the row.
        let names = unescaped(text)
        // A manifest that doesn't parse can't be shown to have none: one that names a field is said to have it.
        // So is one with a field written twice (`StrictJSON` refuses it): which one dstack runs is not teemoon's to guess.
        guard let manifest = try? StrictJSON(text) else { return fields.contains { count(of: $0, in: names) > 0 } }
        return fields.contains { hasText(manifest[$0]) }
    }

    /// `text` with each `\uXXXX` as its character, in UTF-16. For counting names only, never for reading a value.
    private static func unescaped(_ text: String) -> [UInt16] {
        let units = Array(text.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var i = 0
        while i < units.count {
            if units[i] == 0x5C, i + 6 <= units.count, units[i + 1] == 0x75,
               let code = hex(units[(i + 2)..<(i + 6)]) {
                out.append(code)
                i += 6
            } else {
                out.append(units[i])
                i += 1
            }
        }
        return out
    }

    private static func hex(_ digits: ArraySlice<UInt16>) -> UInt16? {
        var value: UInt16 = 0
        for d in digits {
            guard let digit = Unicode.Scalar(d).flatMap({ Character($0).hexDigitValue }), d < 0x80 else { return nil }
            value = value << 4 | UInt16(digit)
        }
        return value
    }

    /// How often `"field"` stands in `units`, compared unit by unit: a Swift text search would miss a name before a combining mark.
    private static func count(of field: String, in units: [UInt16]) -> Int {
        let name = Array("\"\(field)\"".utf16)
        guard units.count >= name.count else { return 0 }
        return (0...(units.count - name.count)).count { units[$0] == name[0] && units[$0..<($0 + name.count)].elementsEqual(name) }
    }

    /// dstack hands the shell whatever stands there, so a value that is no string counts too, and so does a text of characters
    /// only Unicode calls space: to bash U+00A0 is a command's name. The self-verify script reads it the same way (`start_scripts`).
    private static func hasText(_ value: StrictJSON?) -> Bool {
        switch value {
        case nil, .null: false
        case .string(let text): text.unicodeScalars.contains { !" \t\r\n".unicodeScalars.contains($0) }
        case .array(let list): list.contains { hasText($0) }
        default: true
        }
    }
}

/// What the trust screen and the copied report say beside a start script. DRAFT words (2026-12-23), one place; Android's are the same.
enum StartScriptCopy {
    /// Under the images the manifest names. `attested`: this machine's verified quote commits to the manifest; never say it without that.
    static func row(attested: Bool) -> String {
        attested ? "near.ai also runs a start script on this machine. its text is part of what was attested, but teemoon doesn't check what it does."
                 : "near.ai also runs a start script on this machine. teemoon doesn't check what it does."
    }

    /// After a sentence that is true of the Compose file and says nothing of the script beside it.
    static let notCovered = "this doesn't cover the start script."

    /// On the row of an image that the Compose file doesn't name. DRAFT (2026-12-24).
    static let named = "named in the start script."

    /// The copied report's line; nil when no machine has one.
    static func report(model: Bool, gateway: Bool) -> String? {
        let machines = [model ? "model" : nil, gateway ? "gateway" : nil].compactMap { $0 }
        return machines.isEmpty ? nil : "Start script (\(machines.joined(separator: " and "))): present, not checked by teemoon"
    }
}
