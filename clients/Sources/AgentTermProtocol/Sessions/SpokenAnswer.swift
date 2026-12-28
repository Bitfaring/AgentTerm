import Foundation

/// What of an agent's answer is read aloud. Agents write Markdown, meant to
/// be looked at: its marks are not said, and code, which nobody can follow
/// by ear, is left out.
public enum SpokenAnswer {
    /// The answer's paragraphs, in order; none when it is all code.
    public static func paragraphs(of answer: String) -> [String] {
        var spoken: [String] = []
        /// What closes the code block being passed over.
        var fence: Substring?
        for line in answer.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = line.drop { $0 == " " || $0 == "\t" }
            if let open = fence {
                if line.hasPrefix(open) { fence = nil }
                continue
            }
            if let mark = line.first, mark == "`" || mark == "~", line.prefix(3) == String(repeating: mark, count: 3) {
                fence = line.prefix { $0 == mark }
                continue
            }
            let words = said(of: line)
            if words.contains(where: { $0.isLetter || $0.isNumber }) { spoken.append(words) }
        }
        return spoken
    }

    private static func said(of line: Substring) -> String {
        var line = String(line)
        if line.hasPrefix("|") {
            line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        for (pattern, kept) in marks { line = line.replacingOccurrences(of: pattern, with: kept, options: .regularExpression) }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static let marks: [(pattern: String, kept: String)] = [
        // A heading, a quote, a list's bullet with its box.
        ("^(?:#{1,6}\\s+|>\\s*|[-*+]\\s+)+(?:\\[[ xX]\\]\\s+)?", ""),
        // A picture, then a link: by its words, or by its site.
        ("!\\[[^\\]]*\\]\\([^)]*\\)", ""),
        ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1"),
        ("<?https?://(?:www\\.)?([^/\\s>)]+)[^\\s>)]*>?", "$1"),
        // Emphasis; an underscore within a name is the name's.
        ("\\*\\*|__|~~|`", ""),
        ("(?<![\\w*])\\*(?=\\S)([^*]+)(?<=\\S)\\*(?![\\w*])", "$1"),
        ("(?<!\\w)_(?=\\S)([^_]+)(?<=\\S)_(?!\\w)", "$1"),
    ]
}

/// The words of reading aloud, the same on every device.
public enum SpokenWords {
    /// Its part of Settings.
    public static let settings = "Read Aloud"
    public static let start = "Read Answer Aloud"
    public static let stop = "Stop Reading"
    public static let automatic = "Read Answers Aloud"
    public static let automaticDetail = "When the agent you are looking at is done, its answer is read to you, on the device you are using the session from. Code is left out."
    public static let rate = "Speaking Rate"
    public static let voice = "Voice"
    public static let language = "Language"
    public static let automaticVoice = "Automatic"
    public static let sample = "Play Sample"
    #if os(macOS)
    public static let voiceDetail = "Automatic takes the best voice on this Mac. More can be downloaded in System Settings > Accessibility > Read & Speak."
    #else
    public static let voiceDetail = "Automatic takes the best voice on this device. More can be downloaded in Settings > Accessibility > Read & Speak > Voices."
    #endif
    /// An answer as an agent gives one, to try a voice with: by the code of
    /// the language it is in.
    public static let sampleAnswers = [
        "en": "I fixed the login test and ran all of the tests again. They all pass now. Shall I commit the change?",
        "vi": "Mình đã sửa lỗi đăng nhập và chạy lại toàn bộ bài kiểm tra. Tất cả đều đạt. Bạn có muốn mình commit thay đổi này không?",
        "es": "He corregido la prueba de inicio de sesión y he vuelto a ejecutar todas las pruebas. Todas pasan. ¿Quieres que guarde el cambio?",
        "fr": "J'ai corrigé le test de connexion et relancé tous les tests. Ils passent tous. Veux-tu que j'enregistre la modification ?",
        "de": "Ich habe den Login-Test repariert und alle Tests noch einmal ausgeführt. Alle sind erfolgreich. Soll ich die Änderung übernehmen?",
        "pt": "Corrigi o teste de login e executei todos os testes de novo. Todos passaram. Quer que eu salve a alteração?",
        "it": "Ho corretto il test di accesso e ho rieseguito tutti i test. Sono tutti superati. Vuoi che salvi la modifica?",
        "ja": "ログインのテストを修正し、すべてのテストをもう一度実行しました。すべて成功しています。変更をコミットしますか？",
        "ko": "로그인 테스트를 고치고 모든 테스트를 다시 실행했습니다. 모두 통과했습니다. 변경 사항을 커밋할까요?",
        "zh": "我修复了登录测试，并重新运行了所有测试。全部通过。要提交这次修改吗？",
    ]
    /// How good a voice is, when it is better than usual.
    public static func quality(isEnhanced: Bool, isPremium: Bool) -> String? { isPremium ? "Premium" : isEnhanced ? "Enhanced" : nil }
    public static let nothing = "The agent's last answer is known once it is done"
    public static let onlyCode = "There is only code in this answer, which is not read aloud."
    public static func noVoice(_ language: String) -> String {
        #if os(macOS)
        "This Mac has no voice for \(language). Add one in System Settings > Accessibility > Read & Speak."
        #else
        "This device has no voice for \(language). Add one in Settings > Accessibility > Read & Speak > Voices."
        #endif
    }
}
