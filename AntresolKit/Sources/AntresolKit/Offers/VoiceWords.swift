import Foundation

/// Voice-over names that name nobody: a source's word for «a voice-over» or for its kind, in Russian whatever the
/// interface's language is. The kind and the language the server read from them are said in the interface's language
/// instead.
public enum VoiceWords {
    private static let words: Set<String> = [
        "озвучка", "перевод", "по умолчанию", "дубляж", "дублированный", "дублированная", "дублированное",
        "многоголосый", "многоголосая", "многоголосое", "одноголосый", "одноголосая", "одноголосое",
    ]

    public static func sayNothing(_ name: String) -> Bool {
        words.contains(name.trimmingCharacters(in: .whitespaces).lowercased())
    }
}
