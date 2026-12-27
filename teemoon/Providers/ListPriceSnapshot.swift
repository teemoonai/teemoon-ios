//
//  ListPriceSnapshot.swift
//  teemoon
//
//  GENERATED on 2026-12-26 from two public lists, OpenRouter's
//  /api/v1/models/<id>/endpoints and models.dev's api.json, by the maintainers'
//  release refresh — do not edit by hand; it is regenerated before every release.
//
//  What this is for: a CUSTOM endpoint on a first-party vendor host (a user's
//  own OpenAI, Anthropic, Google, DeepSeek or Mistral key) lists through the
//  generic `/models` probe, which carries no price. This table fills the row
//  when the model id matches exactly. Each number is what OpenRouter lists for
//  the vendor's own standard endpoint, never another host's and never another
//  tier's or region's. Where OpenRouter has no such price, or only a discounted
//  one, it is what models.dev lists under that same vendor: the standard rate,
//  for short prompts. So it is for the vendor's text chat models that only
//  models.dev names, unless it calls them deprecated. (DeepSeek charges double
//  at its peak hours, which a row can't say.) A model with neither has no row
//  and stays blank — a blank row over a borrowed number.
//

import Foundation

enum ListPriceSnapshot {

    static let snapshotDate = "2026-12-26"

    /// Vendor host → the namespace its ids live under below.
    static let hosts: [String: String] = [
        "api.openai.com": "openai",
        "api.anthropic.com": "anthropic",
        "generativelanguage.googleapis.com": "google",
        "api.deepseek.com": "deepseek",
        "api.mistral.ai": "mistralai",
    ]

    /// "namespace/model" → "$input/$output" per 1M tokens.
    static let prices: [String: String] = [
        "anthropic/claude-fable-5":                    "$10.00/$50.00",
        "anthropic/claude-fable-5.1":                  "$10.00/$50.00",
        "anthropic/claude-fable-5.2":                  "$8.00/$40.00",
        "anthropic/claude-haiku-4-5-20251001":         "$1.00/$5.00",
        "anthropic/claude-haiku-4.5":                  "$1.00/$5.00",
        "anthropic/claude-haiku-5.5":                  "$0.10/$0.50",
        "anthropic/claude-opus-4.5":                   "$5.00/$25.00",
        "anthropic/claude-opus-4.6":                   "$5.00/$25.00",
        "anthropic/claude-opus-4.7":                   "$5.00/$25.00",
        "anthropic/claude-opus-4.8":                   "$5.00/$25.00",
        "anthropic/claude-opus-5":                     "$5.00/$25.00",
        "anthropic/claude-opus-5.5":                   "$4.00/$20.00",
        "anthropic/claude-opus-5.6":                   "$4.00/$20.00",
        "anthropic/claude-sonnet-4.6":                 "$3.00/$15.00",
        "anthropic/claude-sonnet-5":                   "$2.00/$10.00",
        "anthropic/claude-sonnet-5.5":                 "$2.00/$10.00",
        "anthropic/claude-sonnet-5.6":                 "$2.00/$10.00",
        "deepseek/deepseek-flash":                     "$0.15/$0.60",
        "deepseek/deepseek-v4-flash":                  "$0.15/$0.60",
        "deepseek/deepseek-v4-flash-vision-exp":       "$0.15/$0.60",
        "deepseek/deepseek-v4-pro":                    "$0.66/$1.98",
        "deepseek/deepseek-v4-pro-0813":               "$0.66/$1.98",
        "deepseek/deepseek-v4.1-flash-1214":           "$0.15/$0.60",
        "google/gemini-2.5-flash-image":               "$0.30/$2.50",
        "google/gemini-2.5-flash-lite":                "$0.10/$0.40",
        "google/gemini-3-flash-preview":               "$0.50/$3.00",
        "google/gemini-3-pro-image":                   "$2.00/$12.00",
        "google/gemini-3.1-flash-image":               "$0.50/$3.00",
        "google/gemini-3.1-flash-image-preview":       "$0.50/$3.00",
        "google/gemini-3.1-flash-lite":                "$0.25/$1.50",
        "google/gemini-3.1-flash-lite-image":          "$0.25/$1.50",
        "google/gemini-3.1-flash-lite-preview":        "$0.25/$1.50",
        "google/gemini-3.1-pro-preview":               "$2.00/$12.00",
        "google/gemini-3.1-pro-preview-customtools":   "$2.00/$12.00",
        "google/gemini-3.5-flash":                     "$1.50/$9.00",
        "google/gemini-3.5-flash-lite":                "$0.30/$2.50",
        "google/gemini-3.6-flash":                     "$1.50/$7.50",
        "google/gemini-3.7-flash":                     "$1.50/$7.50",
        "google/gemini-3.8-flash":                     "$1.50/$7.50",
        "google/gemini-4-argon":                       "$4.00/$20.00",
        "google/gemini-4-carbon":                      "$4.00/$20.00",
        "google/gemini-4-hydrogen":                    "$1.50/$7.50",
        "google/gemini-4-neon":                        "$3.00/$15.00",
        "google/gemini-helium":                        "$1.50/$7.50",
        "google/gemini-nano-banana-2.1":               "$1.50/$7.50",
        "google/gemini-nano-banana-3":                 "$1.50/$7.50",
        "google/gemini-omni-1.1-flash":                "$1.50/$9.00",
        "google/gemini-omni-1.2-flash":                "$1.50/$9.00",
        "mistralai/codestral-2508":                    "$0.30/$0.90",
        "mistralai/deepseek-v4-1-flash-1017":          "$0.30/$1.20",
        "mistralai/ministral-14b-2512":                "$0.20/$0.20",
        "mistralai/ministral-3b-2512":                 "$0.10/$0.10",
        "mistralai/ministral-8b-2512":                 "$0.15/$0.15",
        "mistralai/mistral-5-flash":                   "$0.21/$0.60",
        "mistralai/mistral-5-nano":                    "$0.11/$0.30",
        "mistralai/mistral-large-2512":                "$0.50/$1.50",
        "mistralai/mistral-large-4":                   "$0.70/$2.10",
        "mistralai/mistral-small-2603":                "$0.15/$0.60",
        "mistralai/voxtral-small-2507":                "$0.10/$0.30",
        "mistralai/zai-glm-5-3":                       "$1.40/$4.40",
        "mistralai/zai-glm-5-3-flash":                 "$0.15/$0.50",
        "mistralai/zai-glm-5-4":                       "$1.40/$4.40",
        "openai/gpt-4.1":                              "$2.00/$8.00",
        "openai/gpt-4.1-mini":                         "$0.40/$1.60",
        "openai/gpt-4o":                               "$2.50/$10.00",
        "openai/gpt-4o-2024-08-06":                    "$2.50/$10.00",
        "openai/gpt-4o-2024-11-20":                    "$2.50/$10.00",
        "openai/gpt-4o-mini":                          "$0.15/$0.60",
        "openai/gpt-4o-mini-2024-07-18":               "$0.15/$0.60",
        "openai/gpt-5.1":                              "$1.25/$10.00",
        "openai/gpt-5.2":                              "$1.75/$14.00",
        "openai/gpt-5.2-pro":                          "$21.00/$168.00",
        "openai/gpt-5.3-codex":                        "$1.75/$14.00",
        "openai/gpt-5.4":                              "$2.50/$15.00",
        "openai/gpt-5.4-image-2":                      "$8.00/$15.00",
        "openai/gpt-5.4-mini":                         "$0.75/$4.50",
        "openai/gpt-5.4-nano":                         "$0.20/$1.25",
        "openai/gpt-5.4-pro":                          "$30.00/$180.00",
        "openai/gpt-5.5":                              "$5.00/$30.00",
        "openai/gpt-5.5-pro":                          "$30.00/$180.00",
        "openai/gpt-5.6":                              "$5.00/$30.00",
        "openai/gpt-5.6-luna":                         "$0.20/$1.20",
        "openai/gpt-5.6-luna-pro":                     "$0.20/$1.20",
        "openai/gpt-5.6-sol":                          "$5.00/$30.00",
        "openai/gpt-5.6-sol-pro":                      "$5.00/$30.00",
        "openai/gpt-5.6-terra":                        "$2.00/$12.00",
        "openai/gpt-5.6-terra-pro":                    "$2.00/$12.00",
        "openai/gpt-6-astra":                          "$10.00/$50.00",
        "openai/gpt-6-astra-healthcare":               "$10.00/$50.00",
        "openai/gpt-6-astra-pro":                      "$10.00/$50.00",
        "openai/gpt-6-luna":                           "$0.10/$0.50",
        "openai/gpt-6-luna-healthcare":                "$0.10/$0.50",
        "openai/gpt-6-luna-pro":                       "$0.10/$0.50",
        "openai/gpt-6-sol":                            "$2.00/$10.00",
        "openai/gpt-6-sol-pro":                        "$2.00/$10.00",
        "openai/gpt-6.1-sol":                          "$2.00/$10.00",
        "openai/gpt-6.1-sol-healthcare":               "$2.00/$10.00",
        "openai/gpt-6.1-sol-pro":                      "$2.00/$10.00",
        "openai/gpt-6.1-terra":                        "$1.00/$5.00",
        "openai/gpt-6.1-terra-healthcare":             "$1.00/$5.00",
        "openai/gpt-6.1-terra-pro":                    "$1.00/$5.00",
        "openai/gpt-6.2-astra":                        "$8.00/$40.00",
        "openai/gpt-6.2-astra-healthcare":             "$8.00/$40.00",
        "openai/gpt-6.2-astra-pro":                    "$8.00/$40.00",
        "openai/gpt-6.2-sol":                          "$2.00/$10.00",
        "openai/gpt-6.2-sol-healthcare":               "$2.00/$10.00",
        "openai/gpt-6.2-sol-pro":                      "$2.00/$10.00",
        "openai/gpt-6.3-astra":                        "$8.00/$40.00",
        "openai/gpt-6.3-astra-healthcare":             "$8.00/$40.00",
        "openai/gpt-audio":                            "$2.50/$10.00",
        "openai/gpt-audio-mini":                       "$0.60/$2.40",
    ]

    /// The list price for `modelID` as served by `host`, or "" when the host
    /// is not a first-party vendor here or the id has no exact entry.
    static func price(host: String?, modelID: String) -> String {
        guard let host = host?.lowercased(), let namespace = hosts[host] else { return "" }
        var slug = modelID.lowercased()
        // Google's OpenAI-compat list prefixes every id with "models/".
        if slug.hasPrefix("models/") { slug = String(slug.dropFirst("models/".count)) }
        if let exact = prices[namespace + "/" + slug] { return exact }
        // Anthropic writes versions with a dash on its own API
        // ("claude-opus-4-8") and OpenRouter with a dot ("claude-opus-4.8").
        let dashed = slug.replacingOccurrences(of: ".", with: "-")
        let prefix = namespace + "/"
        return prices.first { entry in
            entry.key.hasPrefix(prefix)
                && entry.key.dropFirst(prefix.count).replacingOccurrences(of: ".", with: "-") == dashed
        }?.value ?? ""
    }
}
