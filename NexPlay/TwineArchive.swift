// TwineArchive.swift
// NexPlay 9.5.0: plays Twine archives, story files that carry only <tw-storydata> and no story format (files saved
// from Twine's library or "Archive", shared source files). They are blank in any browser; Twine itself puts them
// into the story format's page to play them, and so does NexPlay with the formats in TwineFormats/
// (twine-format-<name>-<major>.html, made by tools/twine/make_formats.py; licences in third_party/twine-formats).

import Foundation

enum TwineArchive {
    /// Story text and format of an archive page; nil for a normal, playable story page.
    struct Story {
        let storyData: String
        let name: String
        let format: String
        let formatVersion: String
    }

    static func story(in html: String) -> Story? {
        guard let open = html.range(of: "<tw-storydata", options: .caseInsensitive),
              let close = html.range(of: "</tw-storydata>", options: .caseInsensitive, range: open.upperBound..<html.endIndex)
        else { return nil }
        // A published story has the format's scripts around the story data; an archive has none.
        let outside = String(html[html.startIndex..<open.lowerBound]) + String(html[close.upperBound...])
        if outside.range(of: "<script", options: .caseInsensitive) != nil { return nil }
        guard let tagEnd = html.range(of: ">", range: open.upperBound..<close.lowerBound) else { return nil }
        let tag = String(html[open.lowerBound..<tagEnd.upperBound])
        return Story(storyData: withStartPassage(String(html[open.lowerBound..<close.upperBound]), tag: tag),
                     name: attribute("name", in: tag) ?? "Story",
                     format: attribute("format", in: tag) ?? "",
                     formatVersion: attribute("format-version", in: tag) ?? "")
    }

    /// Passages a story format runs itself; never a start passage.
    private static let specialPassages: Set<String> = [
        "storyinit", "storymenu", "storycaption", "storybanner", "storysubtitle", "storyauthor", "storytitle",
        "storyshare", "storysettings", "storyinterface", "storydata", "storyincludes", "passageready", "passagedone",
        "passageheader", "passagefooter", "storyreadme", "startup", "header", "footer",
    ]

    /// An archive saved before its author picked a start passage has startnode="" and stops with "starting passage
    /// not selected". Then the passage named Start is used, else the first ordinary passage (not special, not a
    /// script/stylesheet/widget/startup/header/footer passage) that no other passage links to, else the first ordinary one.
    static func withStartPassage(_ storyData: String, tag: String) -> String {
        if let start = attribute("startnode", in: tag), !start.trimmingCharacters(in: .whitespaces).isEmpty { return storyData }
        guard let regex = try? NSRegularExpression(pattern: "<tw-passagedata\\b([^>]*)>(.*?)</tw-passagedata>",
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let link = try? NSRegularExpression(pattern: "\\[\\[(.*?)\\]\\]", options: [.dotMatchesLineSeparators])
        else { return storyData }
        let skippedTags: Set<String> = ["script", "stylesheet", "widget", "startup", "header", "footer", "debug-startup"]
        var ordinary: [(pid: String, name: String)] = []
        var linked = Set<String>()
        var named: String?
        for match in regex.matches(in: storyData, range: NSRange(storyData.startIndex..., in: storyData)) {
            guard let headRange = Range(match.range(at: 1), in: storyData),
                  let bodyRange = Range(match.range(at: 2), in: storyData) else { continue }
            let head = " " + String(storyData[headRange])
            guard let pid = attribute("pid", in: head) else { continue }
            let name = unescape(attribute("name", in: head) ?? "")
            let tags = Set((attribute("tags", in: head) ?? "").lowercased().split(separator: " ").map(String.init))
            if name.lowercased() == "start", named == nil { named = pid }
            if !specialPassages.contains(name.lowercased()), tags.isDisjoint(with: skippedTags) { ordinary.append((pid: pid, name: name)) }
            let body = unescape(String(storyData[bodyRange]))
            for found in link.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
                guard let r = Range(found.range(at: 1), in: body) else { continue }
                linked.insert(linkTarget(String(body[r])).lowercased())
            }
        }
        let pick = named ?? ordinary.first(where: { !linked.contains($0.name.lowercased()) })?.pid ?? ordinary.first?.pid
        guard let pid = pick,
              let attr = try? NSRegularExpression(pattern: "\\sstartnode\\s*=\\s*\"[^\"]*\"", options: [.caseInsensitive]),
              let found = attr.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return storyData }
        let fixedTag = (tag as NSString).replacingCharacters(in: found.range, with: " startnode=\"\(pid)\"")
        return fixedTag + storyData.dropFirst(tag.count)
    }

    /// The passage a [[link]] goes to: [[text|target]], [[text->target]], [[target<-text]] or [[target]]
    /// (SugarCube's [[text|target][setter]] keeps only the first part).
    static func linkTarget(_ inner: String) -> String {
        var text = inner
        if let setter = text.range(of: "][") { text = String(text[..<setter.lowerBound]) }
        if let bar = text.range(of: "|", options: .backwards) { return String(text[bar.upperBound...]).trimmingCharacters(in: .whitespaces) }
        if let arrow = text.range(of: "->", options: .backwards) { return String(text[arrow.upperBound...]).trimmingCharacters(in: .whitespaces) }
        if let back = text.range(of: "<-") { return String(text[..<back.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\\s" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 1), in: tag) else { return nil }
        return String(tag[range])
    }

    /// Bundled template names, e.g. "twine-format-sugarcube-2".
    private static var bundledFormats: [String] {
        guard let folder = Bundle.main.resourceURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.filter { $0.hasPrefix("twine-format-") && $0.hasSuffix(".html") }
            .map { String($0.dropLast(5)) }
    }

    /// Same format and major version, else the newest major of that format; a story without a format gets
    /// Harlowe 3 (Twine 2's default).
    static func templateName(format: String, version: String, available: [String]) -> String? {
        let key = format.lowercased().filter { $0.isLetter || $0.isNumber }
        let wanted = key.isEmpty ? "harlowe" : key
        let major = version.split(separator: ".").first.map(String.init) ?? ""
        if !major.isEmpty, available.contains("twine-format-\(wanted)-\(major)") {
            return "twine-format-\(wanted)-\(major)"
        }
        let prefix = "twine-format-\(wanted)-"
        let same = available.filter { $0.hasPrefix(prefix) }
        return same.max { (Int($0.dropFirst(prefix.count)) ?? 0) < (Int($1.dropFirst(prefix.count)) ?? 0) }
    }

    /// The playable page for an archive, or nil (not an archive, or no bundled format for it).
    static func playablePage(from data: Data) -> (page: Data, note: String)? {
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let story = story(in: html),
              let template = templateName(format: story.format, version: story.formatVersion, available: bundledFormats),
              let url = Bundle.main.url(forResource: template, withExtension: "html"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // Name first, then the story: story text may itself contain "{{STORY_NAME}}".
        let page = source.replacingOccurrences(of: "{{STORY_NAME}}", with: story.name)
            .replacingOccurrences(of: "{{STORY_DATA}}", with: story.storyData)
        let wanted = story.format.isEmpty ? "no story format named" : "\(story.format) \(story.formatVersion)"
        return (Data(page.utf8), "Twine archive (\(wanted)): played with NexPlay's \(template.dropFirst("twine-format-".count))")
    }

    /// Scheme handler override: the game's entry page, when it is an archive. Built once per game start.
    /// `note` gets one line for the game log (called on the file queue).
    static func fileOverride(for game: Game, note: ((String) -> Void)?) -> ((String) -> Data?)? {
        guard game.engine == .twine else { return nil }
        let target = game.entry.lowercased()
        let file = Paths.folder(for: game).appendingPathComponent(game.entry)
        let lock = NSLock()
        var built: Data??
        return { path in
            guard path == target else { return nil }
            lock.lock()
            defer { lock.unlock() }
            if let built { return built }
            var result: Data?
            if let data = try? Data(contentsOf: file) {
                if let made = playablePage(from: data) {
                    result = WebCheats.hookHarlowe(made.page) ?? made.page
                    note?(made.note)
                } else if let hooked = WebCheats.hookHarlowe(data) {
                    // 9.13.0: a published Harlowe story: served with its loader reachable by the cheat engine.
                    result = hooked
                }
            }
            built = .some(result)
            return result
        }
    }
}
