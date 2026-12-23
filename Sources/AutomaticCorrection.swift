import Foundation

// Bounded local sentence context. Valid English words and unknown names remain
// unchanged; neighbouring unambiguous words only resolve single-letter tokens.
enum AutomaticCorrection {
    // Keep an already completed word pending while the user edits the next
    // one. Navigation, Return and Tab end the current field's typing sequence.
    static func continuesTyping(keyCode: Int) -> Bool {
        (keyCode <= 50 && ![36, 48].contains(keyCode)) || keyCode == 51
    }

    // A space is a stronger signal than a pause inside a word. When the
    // user keeps typing, the next key invalidates the outstanding check.
    static let settleInterval: TimeInterval = 0.025
    static func idleDelay(afterSpace: Bool, hasBoundary: Bool) -> TimeInterval {
        if afterSpace { return 0.075 }
        return hasBoundary ? 0.24 : 0.55
    }

    static func spaceDelivered(in value: String, caret: Int) -> Bool {
        let text = value as NSString
        guard caret > 0, caret <= text.length,
              let scalar = UnicodeScalar(text.character(at: caret - 1)) else { return false }
        return CharacterSet.whitespaces.contains(scalar)
    }

    struct Plan {
        let range: NSRange
        let text: String
    }
    private struct Word {
        let range: NSRange
        let before: String
        let after: String
        let source: String
        let sourceValid: Bool
        let targetValid: Bool
        var target: String { source == "ru" ? "en" : "ru" }
    }
    static func plan(in value: String, caret: Int, minimumLocation: Int = 0, typingLanguage: String? = nil, onlyLast: Bool = false,
                     valid: (String, String) -> Bool,
                     ignored: (String) -> Bool) -> Plan? {
        let ns = value as NSString
        guard caret > 0, caret <= ns.length else { return nil }
        let prefix = ns.substring(to: caret)
        // Before a space, consider only an unambiguous whole word at the end
        // of the field. Edits inside an existing word wait for its boundary.
        let includeLast = typingLanguage != nil && caret == ns.length && prefix.last?.isLetter == true
        if onlyLast && !includeLast { return nil }
        let completed: String
        if includeLast {
            completed = prefix
        } else {
            guard let boundary = prefix.lastIndex(where: { $0.isWhitespace }) else { return nil }
            completed = String(prefix[...boundary])
        }
        let line = completed.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let window = String(line.suffix(512))
        let offset = completed.utf16.count - window.utf16.count
        let regex = try! NSRegularExpression(pattern: "\\S+")
        let matches = regex.matches(in: window, range: NSRange(location: 0, length: window.utf16.count)).suffix(12)
        let text = window as NSString
        var words: [Word] = []
        for match in matches {
            // A truncated first token is not a complete word.
            if match.range.location == 0 && line.utf16.count > window.utf16.count { continue }
            var token = text.substring(with: match.range)
            var range = NSRange(location: offset + match.range.location, length: match.range.length)
            if onlyLast && NSMaxRange(range) != caret { continue }
            if ignored(token) { continue }
            while let first = token.first, "(«“„\"".contains(first) {
                let width = String(first).utf16.count
                range.location += width
                range.length -= width
                token.removeFirst()
            }
            // A final colon is sentence punctuation. Internal colons and
            // slashes still protect URLs, product identifiers and paths.
            if token.last == ":" {
                range.length -= 1
                token.removeLast()
            }
            guard !Layout.isIdentifier(token), !(token.count > 1 && token.contains(where: \.isLetter) && token == token.uppercased()) else { continue }
            // Prefer the full keyboard token (e.g. ghj,tkf). If it is not a
            // dictionary candidate, retry without trailing sentence punctuation.
            while !token.isEmpty {
                let after = Layout.convert(token)
                let source = Layout.language(in: token) ?? "en"
                let target = source == "ru" ? "en" : "ru"
                if ignored(token) || ignored(after) { break }
                let sourceValid = valid(token, source)
                let targetValid = !after.isEmpty && after.allSatisfy(\.isLetter) && valid(after, target)
                if token.allSatisfy(\.isLetter) || targetValid {
                    words.append(Word(range: range, before: token, after: after, source: source,
                                      sourceValid: sourceValid, targetValid: targetValid))
                    break
                }
                guard let last = token.last, ".,;:!?…\"»”)}".contains(last) else { break }
                range.length -= String(last).utf16.count
                token.removeLast()
            }
        }
        var votes: [String: Int] = [:]
        for word in words where word.before.count >= 2 {
            if word.sourceValid && !word.targetValid { votes[word.source, default: 0] += 1 }
            if !word.sourceValid && word.targetValid { votes[word.target, default: 0] += 1 }
        }
        let edits = words.filter { word in
            guard word.range.location >= minimumLocation, word.before != word.after, word.targetValid else { return false }
            if includeLast, NSMaxRange(word.range) == caret {
                guard word.source == typingLanguage, word.before.count >= 5,
                      word.before.allSatisfy({ $0.isLetter && Layout.language(in: String($0)) == word.source })
                else { return false }
            }
            // This common two-letter marking is also accepted as English by macOS.
            if word.before.lowercased() == "вф" { return false }
            if word.before.count >= 2 { return !word.sourceValid }
            let single = word.target == "ru" ? Set(["а", "в", "и", "к", "о", "с", "у", "я"]) : Set(["i", "I", "a", "A"])
            guard single.contains(word.after.lowercased()) else { return false }
            // A Russian preposition before a product name may have English
            // evidence to its right: отзывы j Voron. Use the preceding word.
            if word.after.lowercased() == "о", let previous = words.last(where: { $0.range.location < word.range.location }) {
                return (previous.source == "ru" && previous.sourceValid && !previous.targetValid) ||
                       (previous.target == "ru" && !previous.sourceValid && previous.targetValid)
            }
            return votes[word.target, default: 0] >= 2 && votes[word.source, default: 0] == 0
        }
        guard let first = edits.first, let last = edits.last else { return nil }
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let replacement = NSMutableString(string: ns.substring(with: range))
        for edit in edits.reversed() {
            replacement.replaceCharacters(in: NSRange(location: edit.range.location - range.location, length: edit.range.length), with: edit.after)
        }
        return Plan(range: range, text: replacement as String)
    }
}
