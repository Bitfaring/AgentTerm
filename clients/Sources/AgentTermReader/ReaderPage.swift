import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// The page a file of the computer's is read in: Markdown as GitHub shows it,
/// or a picture. Nothing in it runs and nothing of it is asked of the web:
/// its own pictures come from the computer (`ComputerFileURL`), and a picture
/// of a web address is only named, as loading it would tell its server.
public enum ReaderPage {
    public static func markdown(_ text: String) -> String {
        page(body: "<article>\(body(of: text))</article>", width: "width=device-width, initial-scale=1")
    }

    public static func picture(at url: URL, named name: String) -> String {
        page(body: "<img class=\"alone\" src=\"\(escape(url.absoluteString))\" alt=\"\(escape(name))\">", width: "width=device-width, initial-scale=1, maximum-scale=10")
    }

    private static func page(body: String, width: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(ComputerFileURL.scheme):; style-src 'unsafe-inline'">
        <meta name="viewport" content="\(width)">
        <style>\(style)</style></head><body>\(body)</body></html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }

    // MARK: Markdown

    static func body(of text: String) -> String {
        var html = GitHubMarkdown.html(MarkdownHTML.flatten(frontMatterAsCode(text)))
        html = replace(html, #"<img src="([^"]*)"([^>]*?) ?/?>"#) { groups in
            let alt = replace(groups[2], #"^.*\balt="([^"]*)".*$"#) { $0[1] }
            let address = groups[1]
            if address.range(of: "^(https?:)?//", options: [.regularExpression, .caseInsensitive]) != nil {
                return "<span class=\"web\">\(alt.isEmpty ? address : alt)</span>"
            }
            let width = MarkdownHTML.width(in: address).map { " width=\"\($0)\"" } ?? ""
            return "<img src=\"\(address.components(separatedBy: "#")[0])\" alt=\"\(alt)\"\(width)>"
        }
        // So that a table of contents leads somewhere.
        var taken: [String: Int] = [:]
        html = replace(html, #"<h([1-6])>(.*?)</h\1>"#) { groups in
            let name = anchor(of: replace(groups[2], "<[^>]*>") { _ in "" })
            let count = taken[name, default: 0]
            taken[name] = count + 1
            return "<h\(groups[1]) id=\"\(escape(count == 0 ? name : "\(name)-\(count)"))\">\(groups[2])</h\(groups[1])>"
        }
        return html
    }

    /// A heading's name in a link, as GitHub makes it.
    private static func anchor(of heading: String) -> String {
        let plain = heading.replacingOccurrences(of: "&amp;", with: "").replacingOccurrences(of: "&quot;", with: "").replacingOccurrences(of: "&lt;", with: "")
            .replacingOccurrences(of: "&gt;", with: "")
        return String(plain.lowercased().compactMap { $0 == " " ? "-" : ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : nil) })
    }

    /// The fields at the top of an agent's own files, which Markdown would
    /// take for a heading.
    private static func frontMatterAsCode(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---"), end > 1 else { return text }
        return (["```"] + lines[1..<end] + ["```"] + lines[(end + 1)...]).joined(separator: "\n")
    }

    /// Replaces every match of `pattern`, given its groups (0 is the whole match).
    private static func replace(_ text: String, _ pattern: String, with make: ([String]) -> String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return text }
        var result = "", end = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text) else { continue }
            result += text[end..<whole.lowerBound]
            result += make((0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" })
            end = whole.upperBound
        }
        return result + text[end...]
    }

    /// GitHub's look, in the app's dark and at the phone's width. A table and
    /// code scroll by themselves, never the page.
    private static let style = """
        :root { color-scheme: dark; -webkit-text-size-adjust: 100%; }
        html, body { margin: 0; background: #16181d; }
        article { color: #dbdbdb; font: -apple-system-body; line-height: 1.55; padding: 12px 18px 48px; max-width: 760px; margin: 0 auto; overflow-wrap: break-word; }
        a { color: #739efa; text-decoration: none; }
        h1, h2, h3, h4, h5, h6 { margin: 1.5em 0 .7em; font-weight: 650; line-height: 1.25; }
        h1:first-child, h2:first-child { margin-top: .4em; }
        h1, h2 { border-bottom: 1px solid #33363d; padding-bottom: .3em; }
        h1 { font-size: 1.6em; } h2 { font-size: 1.35em; } h3 { font-size: 1.15em; } h4, h5, h6 { font-size: 1em; }
        p, ul, ol, table, pre, blockquote { margin: 0 0 1em; }
        ul, ol { padding-left: 1.5em; } li + li { margin-top: .25em; }
        li:has(> input[type="checkbox"]) { list-style: none; margin-left: -1.4em; }
        li > input[type="checkbox"] { margin: 0 .5em 0 0; vertical-align: -1px; }
        code { font: .85em ui-monospace, Menlo, monospace; background: rgba(255,255,255,.09); padding: .15em .35em; border-radius: 5px; }
        pre { background: rgba(255,255,255,.06); border-radius: 8px; padding: 12px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { color: #9a9ca3; border-left: 3px solid #3a3d44; padding: 0 1em; margin-left: 0; margin-right: 0; }
        table { border-collapse: collapse; display: block; overflow-x: auto; }
        th, td { border: 1px solid #3a3d44; padding: 6px 11px; text-align: left; }
        tr:nth-child(2n) { background: rgba(255,255,255,.03); }
        img { max-width: 100%; height: auto; }
        img.alone { display: block; margin: 0 auto; }
        .web { color: #9a9ca3; border: 1px solid #3a3d44; border-radius: 5px; padding: 0 .4em; font-size: .85em; }
        hr { border: 0; border-top: 1px solid #33363d; margin: 1.6em 0; }
        """
}

/// Where a page finds a file of the computer's: an address only the app's own
/// reader answers.
public enum ComputerFileURL {
    public static let scheme = "agentterm-file"

    public static func url(of path: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "computer"
        // "C:\\Users" of a PC has no slash of its own to begin with.
        let slashes = isOfWindows(path) ? "/" + path.replacingOccurrences(of: "\\", with: "/") : path
        parts.path = slashes.hasPrefix("/") ? slashes : "/" + slashes
        return parts.url ?? URL(fileURLWithPath: "/")
    }

    /// Nil for an address that is not one.
    public static func path(of url: URL) -> String? {
        guard url.scheme == scheme, let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.path, path.count > 1 else { return nil }
        return isOfWindows(String(path.dropFirst())) ? String(path.dropFirst()) : path
    }

    private static func isOfWindows(_ path: String) -> Bool { path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil }

    /// What a page is told a picture is.
    public static func mimeType(of path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "svg": return "image/svg+xml"
        case let ending: return "image/" + ending
        }
    }
}

/// Markdown as GitHub makes it into HTML: cmark-gfm with its tables,
/// struck-through text, links found in the text and task lists. Raw HTML of
/// the file, and links that would run something, are left out, as is cmark's
/// safe default.
enum GitHubMarkdown {
    /// The extensions, registered once whichever thread asks first.
    private static let extensions: [String] = {
        cmark_gfm_core_extensions_ensure_registered()
        return ["table", "strikethrough", "autolink", "tasklist"]
    }()

    static func html(_ markdown: String) -> String {
        let names = extensions
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return "" }
        defer { cmark_parser_free(parser) }
        for name in names {
            if let found = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, found) }
        }
        var bytes = Array(markdown.utf8)
        bytes.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buffer.count) { cmark_parser_feed(parser, $0, buffer.count) }
        }
        guard let document = cmark_parser_finish(parser) else { return "" }
        defer { cmark_node_free(document) }
        guard let html = cmark_render_html(document, CMARK_OPT_DEFAULT, cmark_parser_get_syntax_extensions(parser)) else { return "" }
        defer { free(html) }
        return String(cString: html)
    }
}
