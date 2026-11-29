import Foundation
import libxml2

enum StudioDescription {
    private static let linkKey = NSAttributedString.Key(AttributeScopes.FoundationAttributes.LinkAttribute.name)
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func readableText(_ source: String) -> AttributedString? {
        let output = NSMutableAttributedString(string: "")
        let markup = #"</?[a-zA-Z][^>]*>|&(?:[a-zA-Z]+|#\w+);"#
        if source.range(of: markup, options: .regularExpression) != nil,
           let document = htmlReadMemory(source, Int32(source.utf8.count), nil, "UTF-8",
                                         Int32(HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue)) {
            defer { xmlFreeDoc(document) }
            append(xmlDocGetRootElement(document), to: output)
        } else {
            output.append(NSAttributedString(string: source))
        }

        let string = output.string as NSString
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let first = string.rangeOfCharacter(from: content)
        guard first.location != NSNotFound else { return nil }
        let last = string.rangeOfCharacter(from: content, options: .backwards)
        let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let notes = NSMutableAttributedString(attributedString: output.attributedSubstring(from: range))
        let whole = NSRange(location: 0, length: notes.length)
        notes.enumerateAttribute(linkKey, in: whole) { existing, range, _ in
            guard existing == nil else { return }
            detector?.enumerateMatches(in: notes.string, range: range) { match, _, _ in
                if let match, let url = match.url, supported(url) {
                    notes.addAttribute(linkKey, value: url, range: match.range)
                }
            }
        }
        return AttributedString(notes)
    }

    private static func supported(_ url: URL) -> Bool {
        ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "")
    }

    private static func append(_ first: xmlNodePtr?, to output: NSMutableAttributedString) {
        var next = first
        while let node = next {
            next = node.pointee.next
            if node.pointee.type == XML_TEXT_NODE, let value = node.pointee.content {
                output.append(NSAttributedString(string: String(cString: value)))
                continue
            }
            guard node.pointee.type == XML_ELEMENT_NODE else { continue }
            let tag = String(cString: node.pointee.name)
            guard !["head", "script", "style"].contains(tag) else { continue }
            if tag == "br" {
                output.append(NSAttributedString(string: "\n"))
                continue
            }
            let block = ["p", "div", "li", "ul", "ol"].contains(tag)
            if block { finishLine(in: output) }
            if tag == "li" { output.append(NSAttributedString(string: "• ")) }
            let start = output.length
            append(node.pointee.children, to: output)
            if tag == "a", let href = xmlGetProp(node, "href") {
                defer { xmlFree(href) }
                if let url = URL(string: String(cString: href)), supported(url), output.length > start {
                    output.addAttribute(linkKey, value: url, range: NSRange(location: start, length: output.length - start))
                }
            }
            if block { finishLine(in: output) }
        }
    }

    private static func finishLine(in output: NSMutableAttributedString) {
        if output.length > 0, output.mutableString.character(at: output.length - 1) != 10 {
            output.append(NSAttributedString(string: "\n"))
        }
    }
}
