import Foundation

public enum CommandCompletion {
    /// Only the first token completes; the trailing space makes the next Return submit.
    public static func matches(_ draft: String, commands: [JSON]) -> [JSON] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let query = String(draft.dropFirst()).lowercased()
        func score(_ name: String) -> Int? {
            let name = name.lowercased()
            if name == query { return 0 }
            if name.hasPrefix(query) { return 10 + name.count - query.count }
            if name.contains(query) { return 100 + name.count }
            var remaining = name[...]
            for char in query {
                guard let index = remaining.firstIndex(of: char) else { return nil }
                remaining = remaining[name.index(after: index)...]
            }
            return 200 + name.count
        }
        return commands.compactMap { command -> (JSON, Int)? in
            let names = [command["name"].text] + command["aliases"].array.compactMap(\.string)
            guard let rank = names.compactMap(score).min() else { return nil }
            return (command, rank)
        }.sorted { $0.1 == $1.1 ? $0.0["name"].text < $1.0["name"].text : $0.1 < $1.1 }.map(\.0)
    }
}
