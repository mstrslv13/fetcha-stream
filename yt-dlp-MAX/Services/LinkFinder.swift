import Foundation

enum LinkFinder {
    /// Every web link in the text, in order, without repeats.
    static func links(in text: String) -> [String] {
        let bareHosts = #"^(www\.|m\.)?(youtube\.com|youtu\.be|vimeo\.com|twitter\.com|x\.com)/"#
        var seen = Set<String>()
        return text.split(whereSeparator: \.isWhitespace).compactMap { word -> String? in
            var link = String(word)
            if link.range(of: bareHosts, options: [.regularExpression, .caseInsensitive]) != nil {
                link = "https://" + link
            }
            guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return nil }
            return seen.insert(link).inserted ? link : nil
        }
    }
}
