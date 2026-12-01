import Foundation

enum MermaidLabel {
    static func quoted(_ value: String) -> String {
        let escaped = value.unicodeScalars.map { scalar -> String in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                return " "
            }
            if "\"\\%`<>&#".unicodeScalars.contains(scalar) {
                return "#\(scalar.value);"
            }
            return String(scalar)
        }.joined()
        // Mermaid can recognize a direction directive inside a quoted label.
        let label = escaped.replacingOccurrences(
            of: #"(direction)\s+(TB|BT|RL|LR)"#,
            with: "$1#32;$2",
            options: [.regularExpression, .caseInsensitive]
        )
        return "\"\(label.isEmpty ? " " : label)\""
    }
}
