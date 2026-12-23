import SwiftUI

enum CodeHighlight {
    private static let keywords = Set("""
    as async await break case catch class const continue def default defer do echo else elseif enum export extends
    false final finally for foreach from func function guard if implements import in interface is let match new nil
    null package private protected public return self static struct switch throw throws true try type var void while
    yield and or not select insert update delete into values where join on create table order by group limit set
    sudo cd git npm install run docker php artisan composer print
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let hashLanguages = Set(["py", "python", "bash", "sh", "shell", "zsh", "ruby", "rb", "yaml", "yml"])
    private static let patterns = ["#.*", "--.*|/\\*[\\s\\S]*?\\*/", #"//.*|/\*[\s\S]*?\*/"#, "#.*|//.*"].map { comment in
        try! NSRegularExpression(pattern:
            #"("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`]*`)|("# + comment +
            #")|(\b\d+(?:\.\d+)?\b)|(\$?[a-zA-Z_]\w*)(\s*\()?"#)
    }

    static func render(_ code: String, language: String?) -> AttributedString {
        let name = language?.lowercased() ?? ""
        var result = AttributedString(code)
        guard !["text", "txt", "plaintext"].contains(name) else { return result }
        let pattern = patterns[hashLanguages.contains(name) ? 0 : name == "sql" ? 1 : name.isEmpty || name == "php" ? 3 : 2]
        pattern.enumerateMatches(in: code, range: NSRange(code.startIndex..., in: code)) { match, _, _ in
            guard let match else { return }
            let group = match.range(at: 1).location != NSNotFound ? 1 :
                match.range(at: 2).location != NSNotFound ? 2 :
                match.range(at: 3).location != NSNotFound ? 3 : 4
            guard let token = Range(match.range(at: group), in: code),
                  let range = Range(token, in: result) else { return }
            switch group {
            case 1: result[range].foregroundColor = .red
            case 2: result[range].foregroundColor = .secondary
            case 3: result[range].foregroundColor = .blue
            default:
                if keywords.contains(code[token].lowercased()) {
                    result[range].foregroundColor = .purple
                } else if match.range(at: 5).location != NSNotFound || code[token].first == "$" {
                    result[range].foregroundColor = .teal
                }
            }
        }
        return result
    }
}
