#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum MacMenuPreviewText {
    private static let characterLimit = 6_000
    private static let documentLimit = 128_000
    private static let markdownExtensions = ["md", "markdown", "mdown"]
    private static let sourceExtensions = ["swift", "js", "ts", "py", "go", "rs", "sh", "css", "json", "yaml", "yml", "toml", "xml", "csv", "tsv", "log"]

    static func supports(_ row: Summary) -> Bool {
        guard row.kind == "File" else { return true }
        let ext = (row.name as NSString).pathExtension.lowercased()
        return row.type.flatMap { UTType($0)?.conforms(to: .text) } == true ||
            markdownExtensions.contains(ext) || sourceExtensions.contains(ext)
    }

    static func titleFont(for row: Summary) -> Font {
        .system(size: row.historyKind == .code ? 12 : 13, design: row.historyKind == .code ? .monospaced : .default)
    }

    static func content(for clip: Clip, row: Summary, titleWidth: CGFloat,
                        maskSensitive: Bool, maskCodes: Bool, tint: Color,
                        includeUntruncatedText: Bool = false) -> MacMenuPreviewContent? {
        let type = UTType(clip.type)
        let isFile = clip.isFile == true || row.kind == "File"
        let ext = isFile ? (clip.name as NSString).pathExtension.lowercased() : ""
        let isRTF = type?.conforms(to: .rtf) == true || ext == "rtf"
        let isHTML = type?.conforms(to: .html) == true || ["html", "htm"].contains(ext)
        if !includeUntruncatedText, let plain = clip.text, !isFile, plain == row.name, !titleOverflows(row, width: titleWidth) {
            return nil
        }

        func mayShow(_ text: String) -> Bool {
            !text.isEmpty && !HistoryPrivacy.masksSummary(text, sensitive: maskSensitive, codes: maskCodes)
        }
        if let plain = clip.text, !mayShow(plain) { return nil }
        if clip.bytes.count <= documentLimit {
            if isRTF, let rich = NSAttributedString(rtf: clip.bytes, documentAttributes: nil) {
                return mayShow(rich.string) ? .text(limited(rtf(rich))) : nil
            }
            if isHTML, let body = htmlBody(clip.bytes) {
                let rich = htmlText(body, tint: tint)
                return mayShow(String(rich.characters)) ? .text(limited(rich)) : nil
            }
        }
        let fileText = isFile && !isRTF && !isHTML ? String(data: clip.bytes, encoding: .utf8) : nil
        guard let plain = clip.text ?? fileText, mayShow(plain) else { return nil }
        let prefix = plain.prefix(characterLimit)
        let excerpt = String(prefix)
        let clipped = prefix.endIndex != plain.endIndex
        let explicitMarkdown = type?.identifier.contains("markdown") == true || markdownExtensions.contains(ext)
        let inferredMarkdown = !sourceExtensions.contains(ext) && excerpt.range(
            of: #"(?m)^[ \t]{0,3}(?:#{1,6}\s|[>*+-]\s|\d+\.\s|~~~|\x60{3})|\*{1,2}\S[^*\n]*\*{1,2}|_\S[^_\n]*_|\x60[^\x60\n]+\x60|\[[^\]\n]+\]\([^)]+\)|^\S.*\n[=-]{3,}\s*$"#,
            options: .regularExpression
        ) != nil
        var result: AttributedString
        if explicitMarkdown || inferredMarkdown, let markdown = markdown(excerpt, tint: tint) {
            result = markdown
        } else {
            let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clipped, (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
               let json = try? JSONSerialization.jsonObject(with: Data(excerpt.utf8)),
               let formatted = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                result = AttributedString(String(decoding: formatted, as: UTF8.self))
                result.font = .system(size: 13, design: .monospaced)
            } else {
                result = AttributedString(excerpt)
                if row.historyKind == .code || sourceExtensions.contains(ext) {
                    result.font = .system(size: 13, design: .monospaced)
                } else if row.historyKind == .link {
                    result.foregroundColor = tint
                    result.underlineStyle = .single
                }
            }
        }
        if clipped { result.append(AttributedString("…")) }
        return .text(limited(result))
    }

    private static func titleOverflows(_ row: Summary, width: CGFloat) -> Bool {
        guard width > 0 else { return false }
        if row.name.contains(where: \.isNewline) { return true }
        let font = row.historyKind == .code ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 13)
        return (row.name as NSString).size(withAttributes: [.font: font]).width > width
    }

    private static func limited(_ text: AttributedString) -> AttributedString {
        guard text.characters.count > characterLimit else { return text }
        let start = text.characters.startIndex
        let end = text.characters.index(start, offsetBy: characterLimit)
        return AttributedString(text[start..<end]) + AttributedString("…")
    }

    private static func markdown(_ source: String, tint: Color) -> AttributedString? {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: source, options: options),
              !parsed.characters.isEmpty else { return nil }
        var result = AttributedString()
        var previousBlock: Int?
        for run in parsed.runs {
            var part = AttributedString(parsed[run.range])
            if let components = run.presentationIntent?.components, let block = components.first {
                if previousBlock != block.identity {
                    if previousBlock != nil { result.append(AttributedString("\n")) }
                    if let item = components.first(where: { if case .listItem = $0.kind { return true }; return false }),
                       case let .listItem(ordinal) = item.kind {
                        let ordered = components.contains { if case .orderedList = $0.kind { return true }; return false }
                        result.append(AttributedString(ordered ? "\(ordinal). " : "• "))
                    }
                    previousBlock = block.identity
                }
                switch block.kind {
                case let .header(level): part.font = heading(level)
                case .codeBlock: part.font = .system(size: 13, design: .monospaced)
                default: break
                }
            }
            if part.link != nil {
                part.link = nil
                part.foregroundColor = tint
                part.underlineStyle = .single
            }
            if part.inlinePresentationIntent?.contains(.code) == true {
                part.font = .system(size: 13, design: .monospaced)
            }
            result.append(part)
        }
        return result
    }

    private static func heading(_ level: Int) -> Font {
        .system(size: level == 1 ? 21 : 17, weight: .semibold)
    }

    private static func rtf(_ text: NSAttributedString) -> AttributedString {
        var result = AttributedString()
        let string = text.string as NSString
        let range = string.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: min(text.length, characterLimit)))
        text.enumerateAttributes(in: range) { attributes, span, _ in
            var part = AttributedString(string.substring(with: span))
            if let font = attributes[.font] as? NSFont {
                let traits = NSFontManager.shared.traits(of: font)
                var style = Font.system(size: min(max(font.pointSize, 12), 24), weight: traits.contains(.boldFontMask) ? .bold : .regular,
                                        design: font.isFixedPitch ? .monospaced : .default)
                if traits.contains(.italicFontMask) { style = style.italic() }
                part.font = style
            }
            if (attributes[.underlineStyle] as? Int ?? 0) != 0 { part.underlineStyle = .single }
            if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { part.strikethroughStyle = .single }
            result.append(part)
        }
        if range.length < text.length { result.append(AttributedString("…")) }
        return result
    }

    private static func htmlBody(_ bytes: Data) -> XMLElement? {
        let options: XMLNode.Options = [.documentTidyHTML, .nodeLoadExternalEntitiesNever]
        // Clipboard fragments can omit a charset. The string initializer preserves decoded UTF-8.
        let document = String(data: bytes, encoding: .utf8).flatMap {
            try? XMLDocument(xmlString: $0, options: options)
        } ?? (try? XMLDocument(data: bytes, options: options))
        return document?.rootElement()?.elements(forName: "body").first
    }

    private static func htmlText(_ node: XMLNode, tint: Color) -> AttributedString {
        if node.kind == .text { return AttributedString(node.stringValue ?? "") }
        let tag = node.name?.lowercased()
        if ["script", "style", "iframe", "object", "noscript"].contains(tag ?? "") { return AttributedString() }
        if tag == "br" { return AttributedString("\n") }
        var text = AttributedString()
        for child in node.children ?? [] { text.append(htmlText(child, tint: tint)) }
        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            text.font = heading(tag == "h1" ? 1 : 2)
            text.append(AttributedString("\n"))
        case "p", "div", "blockquote", "tr": text.append(AttributedString("\n"))
        case "li": text = AttributedString("• ") + text + AttributedString("\n")
        case "b", "strong": text.inlinePresentationIntent = .stronglyEmphasized
        case "i", "em": text.inlinePresentationIntent = .emphasized
        case "code", "pre":
            text.font = .system(size: 13, design: .monospaced)
            if tag == "pre" { text.append(AttributedString("\n")) }
        case "a", "u":
            text.underlineStyle = .single
            if tag == "a" { text.foregroundColor = tint }
        default: break
        }
        return text
    }
}
#endif
