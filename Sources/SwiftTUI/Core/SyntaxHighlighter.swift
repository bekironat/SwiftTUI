import Foundation

// MARK: - Zero-Dependency Multi-Language Terminal Syntax Highlighter

/// Languages supported by SwiftTUI's built-in `SyntaxHighlighter`.
public enum SyntaxLanguage: String, CaseIterable, Equatable, Hashable, Sendable {
    case swift
    case sql
    case json
    case python
    case javascript
    case typescript
    case bash
    case yaml
    case rust
    case go
    case diff
    case plain

    /// Resolves a Markdown fenced code block tag (e.g. `"ts"`, `"py"`, `"sh"`, `"rs"`, `"yml"`) to a `SyntaxLanguage`.
    public init(alias: String) {
        switch alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "swift": self = .swift
        case "sql", "sqlite", "postgres", "psql": self = .sql
        case "json", "jsonc": self = .json
        case "py", "python", "python3": self = .python
        case "js", "jsx", "javascript": self = .javascript
        case "ts", "tsx", "typescript": self = .typescript
        case "sh", "bash", "zsh", "shell": self = .bash
        case "yml", "yaml": self = .yaml
        case "rs", "rust": self = .rust
        case "go", "golang": self = .go
        case "diff", "patch": self = .diff
        default: self = .plain
        }
    }
}

/// Zero-dependency single-pass syntax highlighter producing `[StyledSpan]` themed via `Theme`.
public enum SyntaxHighlighter {
    private static let swiftKeywords: Set<String> = [
        "import", "struct", "class", "enum", "protocol", "extension", "actor", "func", "init", "deinit",
        "let", "var", "public", "private", "internal", "fileprivate", "open", "static", "final", "mutating",
        "override", "async", "await", "throws", "rethrows", "try", "catch", "throw", "return", "if", "else",
        "guard", "switch", "case", "default", "for", "in", "while", "repeat", "break", "continue", "where",
        "true", "false", "nil", "self", "Self", "super", "some", "any", "inout", "defer", "do", "as", "is",
        "typealias", "associatedtype", "nonisolated", "sending", "consuming", "borrowing"
    ]
    private static let sqlKeywords: Set<String> = [
        "select", "from", "where", "join", "inner", "left", "right", "outer", "on", "as", "group", "by",
        "order", "having", "limit", "offset", "insert", "into", "values", "update", "set", "delete",
        "create", "table", "view", "index", "drop", "alter", "primary", "key", "foreign", "references",
        "not", "null", "and", "or", "in", "is", "like", "between", "distinct", "case", "when", "then",
        "else", "end", "count", "sum", "avg", "min", "max", "union", "all", "explain", "query", "plan",
        "begin", "commit", "rollback", "transaction", "integer", "text", "real", "blob"
    ]
    private static let pythonKeywords: Set<String> = [
        "def", "class", "import", "from", "as", "if", "elif", "else", "for", "in", "while", "return",
        "yield", "try", "except", "finally", "raise", "with", "async", "await", "lambda", "pass", "break",
        "continue", "True", "False", "None", "and", "or", "not", "is", "global", "nonlocal", "match", "case"
    ]
    private static let jsTsKeywords: Set<String> = [
        "import", "export", "from", "default", "const", "let", "var", "function", "class", "extends",
        "implements", "interface", "type", "enum", "async", "await", "return", "if", "else", "switch",
        "case", "for", "of", "in", "while", "try", "catch", "finally", "throw", "new", "this", "super",
        "true", "false", "null", "undefined", "typeof", "instanceof", "readonly", "public", "private"
    ]
    private static let rustKeywords: Set<String> = [
        "fn", "let", "mut", "pub", "struct", "enum", "trait", "impl", "for", "in", "while", "loop",
        "if", "else", "match", "return", "use", "mod", "crate", "self", "Self", "super", "async", "await",
        "move", "ref", "where", "type", "const", "static", "unsafe", "true", "false", "Some", "None", "Ok", "Err"
    ]
    private static let goKeywords: Set<String> = [
        "package", "import", "func", "type", "struct", "interface", "map", "chan", "var", "const",
        "if", "else", "for", "range", "switch", "case", "default", "select", "go", "defer", "return",
        "break", "continue", "true", "false", "nil", "make", "new", "append", "len", "cap", "error"
    ]
    private static let bashKeywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
        "function", "export", "local", "return", "exit", "echo", "cd", "set", "unset", "true", "false"
    ]

    /// Highlights a single line of source code in `language` using semantic colors from `theme`.
    public static func highlight(
        line: String,
        language: SyntaxLanguage,
        theme: Theme = .dark,
        background: Color? = nil
    ) -> [StyledSpan] {
        let bg = background ?? theme.surface
        let baseStyle = CellStyle(fg: theme.primary, bg: bg)

        if language == .plain || line.isEmpty {
            return [StyledSpan(line, style: baseStyle)]
        }

        if language == .diff {
            if line.hasPrefix("+++") || line.hasPrefix("---") {
                return [StyledSpan(line, style: CellStyle(fg: theme.accent, bg: bg, modifiers: [.bold]))]
            } else if line.hasPrefix("@@") {
                return [StyledSpan(line, style: CellStyle(fg: .brightMagenta, bg: bg, modifiers: [.bold]))]
            } else if line.hasPrefix("+") {
                return [StyledSpan(line, style: CellStyle(fg: theme.success, bg: bg))]
            } else if line.hasPrefix("-") {
                return [StyledSpan(line, style: CellStyle(fg: theme.error, bg: bg))]
            }
            return [StyledSpan(line, style: baseStyle)]
        }

        let keywordStyle = CellStyle(fg: .brightMagenta, bg: bg, modifiers: [.bold])
        let typeStyle = CellStyle(fg: theme.accent, bg: bg)
        let stringStyle = CellStyle(fg: theme.success, bg: bg)
        let numberStyle = CellStyle(fg: theme.warning, bg: bg)
        let commentStyle = CellStyle(fg: theme.muted, bg: bg, modifiers: [.italic])
        let decoratorStyle = CellStyle(fg: .brightYellow, bg: bg)

        let chars = Array(line)
        let n = chars.count
        var i = 0
        var spans: [StyledSpan] = []

        func emit(_ text: String, _ style: CellStyle) {
            if let last = spans.last, last.style == style {
                spans[spans.count - 1].text.append(text)
            } else {
                spans.append(StyledSpan(text, style: style))
            }
        }

        while i < n {
            let ch = chars[i]

            // Line comments: //, --, #
            if (ch == "/" && i + 1 < n && chars[i + 1] == "/" && (language == .swift || language == .javascript || language == .typescript || language == .rust || language == .go)) ||
               (ch == "-" && i + 1 < n && chars[i + 1] == "-" && language == .sql) ||
               (ch == "#" && (language == .python || language == .bash || language == .yaml)) {
                emit(String(chars[i..<n]), commentStyle)
                break
            }

            // Strings: "...", '...', `...`
            if ch == "\"" || ch == "'" || (ch == "`" && (language == .javascript || language == .typescript || language == .go)) {
                let quote = ch
                var j = i + 1
                while j < n {
                    if chars[j] == "\\" && j + 1 < n {
                        j += 2
                        continue
                    }
                    if chars[j] == quote {
                        j += 1
                        break
                    }
                    j += 1
                }
                let raw = String(chars[i..<j])
                // JSON object key highlighting ("key": ...)
                if language == .json && quote == "\"" {
                    var k = j
                    while k < n && chars[k] == " " { k += 1 }
                    if k < n && chars[k] == ":" {
                        emit(raw, typeStyle)
                        i = j
                        continue
                    }
                }
                emit(raw, stringStyle)
                i = j
                continue
            }

            // Decorators / attributes / shell vars: @MainActor, $VAR
            if (ch == "@" && (language == .swift || language == .python || language == .typescript)) ||
               (ch == "$" && language == .bash) {
                var j = i + 1
                while j < n && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") {
                    j += 1
                }
                emit(String(chars[i..<j]), decoratorStyle)
                i = j
                continue
            }

            // Numbers
            if ch.isNumber {
                var j = i + 1
                while j < n && (chars[j].isNumber || chars[j] == "." || chars[j] == "_" || chars[j] == "x" || chars[j] == "X" || (chars[j].isHexDigit && j > i + 1)) {
                    j += 1
                }
                emit(String(chars[i..<j]), numberStyle)
                i = j
                continue
            }

            // Identifiers, keywords, YAML keys
            if ch.isLetter || ch == "_" {
                var j = i + 1
                while j < n && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || (language == .yaml && chars[j] == "-")) {
                    j += 1
                }
                let word = String(chars[i..<j])
                if language == .yaml && j < n && chars[j] == ":" {
                    emit(word, typeStyle)
                } else if isKeyword(word, in: language) {
                    emit(word, keywordStyle)
                } else if word.first?.isUppercase == true && language != .sql && language != .bash && language != .yaml {
                    emit(word, typeStyle)
                } else {
                    emit(word, baseStyle)
                }
                i = j
                continue
            }

            emit(String(ch), baseStyle)
            i += 1
        }

        return spans.isEmpty ? [StyledSpan("", style: baseStyle)] : spans
    }

    private static func isKeyword(_ word: String, in language: SyntaxLanguage) -> Bool {
        switch language {
        case .swift: return swiftKeywords.contains(word)
        case .sql: return sqlKeywords.contains(word.lowercased())
        case .json: return word == "true" || word == "false" || word == "null"
        case .python: return pythonKeywords.contains(word)
        case .javascript, .typescript: return jsTsKeywords.contains(word)
        case .bash: return bashKeywords.contains(word)
        case .yaml: return word == "true" || word == "false" || word == "null" || word == "yes" || word == "no"
        case .rust: return rustKeywords.contains(word)
        case .go: return goKeywords.contains(word)
        case .diff, .plain: return false
        }
    }
}
