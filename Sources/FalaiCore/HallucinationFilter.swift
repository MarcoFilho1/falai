import Foundation

/// Limpa o que o Whisper inventa em silêncio/ruído: créditos de legenda, "Obrigado."
/// sozinho, marcações como "[Música]" e frases repetidas em laço.
public enum HallucinationFilter {
    /// Frases que, sozinhas, são alucinação típica em pt (comparadas já normalizadas).
    private static let aloneOnly: Set<String> = [
        "obrigado", "obrigada", "muito obrigado", "muito obrigada",
        "obrigado por assistir", "obrigada por assistir", "obrigado pela atencao",
        "tchau", "tchau tchau", "ate a proxima", "ate o proximo video",
        "inscreva se no canal", "se inscreva no canal",
        "thank you", "thank you for watching", "thanks for watching", // o Whisper escapa para o inglês em silêncio
    ]
    /// Trechos que denunciam crédito de legenda: removidos mesmo no meio de fala real.
    private static let creditMarkers = ["amara org", "amaraorg", "legendas pela comunidade", "legendado por", "legendas por"]
    /// Marcações entre parênteses que o Whisper usa para som, não fala.
    private static let soundTags: Set<String> = ["risos", "risada", "musica", "aplausos", "silencio", "ruido", "tosse", "suspiro"]

    /// Um trecho e também o ditado inteiro (`cleanSegment` + `dropLoneFiller`).
    public static func clean(_ text: String) -> String {
        dropLoneFiller(cleanSegment(text))
    }

    /// Por trecho: tira marcações, créditos de legenda e frases repetidas em laço.
    /// "Obrigado." sozinho fica: só o texto do ditado inteiro decide (`dropLoneFiller`).
    public static func cleanSegment(_ text: String) -> String {
        collapseRepeats(splitSentences(removeTags(text)))
            .filter { !isCredit($0) }
            .joined(separator: " ")
    }

    /// No ditado inteiro: se só sobrou frase solta típica ("Obrigado.", "Tchau."), vira "".
    /// "Pode mandar. Obrigado." fica como está.
    public static func dropLoneFiller(_ text: String) -> String {
        let sentences = splitSentences(text)
        if sentences.allSatisfy({ aloneOnly.contains(normalize($0)) || normalize($0).isEmpty }) {
            return ""
        }
        return text
    }

    /// Tira "[...]" e "(risos)"-like; colapsa espaços.
    private static func removeTags(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        let parens = try! NSRegularExpression(pattern: #"\(([^)]*)\)"#)
        for match in parens.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
            guard let whole = Range(match.range, in: out), let inner = Range(match.range(at: 1), in: out) else { continue }
            if soundTags.contains(normalize(String(out[inner]))) {
                out.replaceSubrange(whole, with: " ")
            }
        }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Divide depois de . ! ? … seguidos de espaço ou fim ("Amara.org" não quebra).
    private static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            current.append(c)
            let atBoundary = i + 1 == chars.count || chars[i + 1].isWhitespace
            if ".!?…".contains(c), atBoundary {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences
    }

    /// 3+ frases iguais seguidas viram uma só (duas seguidas podem ser fala real).
    private static func collapseRepeats(_ sentences: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < sentences.count {
            let key = normalize(sentences[i])
            var j = i + 1
            while j < sentences.count, normalize(sentences[j]) == key { j += 1 }
            let run = j - i
            out += run >= 3 ? [sentences[i]] : Array(sentences[i..<j])
            i = j
        }
        return out
    }

    private static func isCredit(_ sentence: String) -> Bool {
        let n = normalize(sentence)
        return creditMarkers.contains { n.contains($0) }
    }

    /// Minúsculas, sem acento, só letras/dígitos separados por um espaço.
    private static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }
}
