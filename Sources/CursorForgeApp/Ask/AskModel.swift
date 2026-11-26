import Foundation

/// The Claude models offered in the ask bar. `id` is passed to Claude Code's
/// `--model` (empty = whatever Claude Code itself defaults to).
enum AskModel: String, CaseIterable, Identifiable {
    case sonnet, opus, opusPrevious, haiku, fable, claudeDefault
    var id: String { rawValue }

    var modelID: String {
        switch self {
        case .sonnet: "claude-sonnet-5-5"
        case .opus: "claude-opus-5-5"
        case .opusPrevious: "claude-opus-5"
        case .haiku: "claude-haiku-5-5"
        case .fable: "claude-fable-5-2"
        case .claudeDefault: ""
        }
    }

    var title: String {
        switch self {
        case .sonnet: "Sonnet 5.5"
        case .opus: "Opus 5.5"
        case .opusPrevious: "Opus 5"
        case .haiku: "Haiku 5.5"
        case .fable: "Fable 5.2"
        case .claudeDefault: "Claude Code default"
        }
    }

    var detail: String {
        switch self {
        case .sonnet: "Balanced: quick and thorough"
        case .opus: "Most capable Opus; needs Claude Code 2.1.280+"
        case .opusPrevious: "Very capable, works on older Claude Code"
        case .haiku: "Fastest, lightest on your usage"
        case .fable: "Most capable; may need usage credits"
        case .claudeDefault: "Whatever Claude Code is set to"
        }
    }

    var symbol: String {
        switch self {
        case .sonnet: "sparkles"
        case .opus, .opusPrevious: "brain.head.profile"
        case .haiku: "hare"
        case .fable: "star.circle"
        case .claudeDefault: "gearshape"
        }
    }

    /// The saved choice (Settings / last used in the ask bar).
    static var saved: AskModel {
        AskModel(rawValue: UserDefaults.standard.string(forKey: Pref.askModel) ?? "") ?? .sonnet
    }

    /// Friendly name for a model ID reported back by Claude Code.
    static func displayName(for id: String) -> String {
        if let known = allCases.first(where: { !$0.modelID.isEmpty && id.hasPrefix($0.modelID) && id.count - $0.modelID.count < 10 }) {
            return known.title
        }
        // e.g. "claude-haiku-4-5-20251001" -> "Haiku 4.5"
        let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix { $0.count <= 2 && $0.allSatisfy(\.isNumber) }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " \(version)")
    }
}
