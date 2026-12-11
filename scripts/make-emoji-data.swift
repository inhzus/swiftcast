// Generates the Emoji plugin's data from Unicode's emoji list and CLDR's emoji names and keywords.
// scripts/make-emoji-data.sh runs it before each build into Sources/EmojiPlugin/Resources, which isn't in git.
//
//   emoji.tsv     one line per emoji, in Unicode's order:
//                 emoji ⇥ group ⇥ English name ⇥ English keywords, joined with "|"
//   <lang>.tsv    emoji ⇥ name ⇥ keywords, for each other language
//
// Only fully-qualified emoji, without skin-tone variants or the Component group.
// The versions are pinned to what macOS 26, the oldest supported, can draw.
import Foundation

let emojiVersion = "16.0"
let cldrVersion = "46.0.0"  // CLDR 46 annotates Emoji 16.0
/// CLDR locales bundled besides English; each becomes `<lang>.tsv`. Keep it in step with
/// `EmojiData.bundledLanguages`. make-emoji-data.sh takes the list of files from what this writes.
let languages = ["zh", "zh-Hant", "ja", "ko", "de", "fr", "es", "pt", "it", "ru"]

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Sources/EmojiPlugin/Resources")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(1)
}

/// 30 seconds without data, or two minutes in all, fails an attempt, so a stalled download
/// can't hang the build.
let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 120
    return URLSession(configuration: configuration)
}()

/// Downloads `url`, trying up to three times; exits if it can't, so the build fails.
/// Network errors, server errors (5xx) and rate limiting (429) are retried; other HTTP errors,
/// such as 404, fail at once.
func fetch(_ url: String) async -> Data {
    let request = URLRequest(url: URL(string: url)!)
    let attempts = 3
    let backoff: [UInt64] = [1, 3]
    for attempt in 1...attempts {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, !data.isEmpty { return data }
            FileHandle.standardError.write("attempt \(attempt)/\(attempts): \(url): HTTP \(status), \(data.count) bytes\n".data(using: .utf8)!)
            if status != 200, status != 429, !(500...599).contains(status) { break }
        } catch {
            FileHandle.standardError.write("attempt \(attempt)/\(attempts): \(url): \(error.localizedDescription)\n".data(using: .utf8)!)
        }
        if attempt < attempts {
            try? await Task.sleep(nanoseconds: backoff[attempt - 1] * 1_000_000_000)
        }
    }
    fail("can't download \(url)")
}

/// Fewer emoji than this means the download or parsing went wrong (Emoji 16.0 has about 1,900).
let minimumEmoji = 1000

/// CLDR keys leave out the emoji variation selector.
func key(_ emoji: String) -> String {
    String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0.value != 0xFE0F }))
}

/// Text that can't break the file's tabs, lines or keyword separators.
func clean(_ text: String) -> String {
    text.replacingOccurrences(of: "\t", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "|", with: " ")
        .trimmingCharacters(in: .whitespaces)
}

// MARK: - The emoji list

let skinTones: ClosedRange<UInt32> = 0x1F3FB...0x1F3FF
var emojis: [(emoji: String, group: String)] = []
var group = ""
let test = String(decoding: await fetch("https://unicode.org/Public/emoji/\(emojiVersion)/emoji-test.txt"), as: UTF8.self)
for line in test.split(separator: "\n") {
    if line.hasPrefix("# group: ") {
        group = String(line.dropFirst("# group: ".count))
        continue
    }
    guard !line.hasPrefix("#"), group != "Component",
          let semicolon = line.firstIndex(of: ";"), let hash = line.firstIndex(of: "#"),
          line[line.index(after: semicolon)..<hash].trimmingCharacters(in: .whitespaces) == "fully-qualified"
    else { continue }
    let scalars = line[..<semicolon].split(separator: " ").compactMap { UInt32($0, radix: 16).flatMap(Unicode.Scalar.init) }
    guard !scalars.contains(where: { skinTones.contains($0.value) }) else { continue }
    emojis.append((String(String.UnicodeScalarView(scalars)), group))
}
if emojis.count < minimumEmoji {
    fail("only \(emojis.count) emoji in emoji-test.txt")
}

// MARK: - Names and keywords

/// Name and keywords by emoji key, from CLDR's annotations and derived annotations.
func annotations(_ language: String) async -> [String: (name: String, keywords: [String])] {
    var result: [String: (name: String, keywords: [String])] = [:]
    let base = "https://raw.githubusercontent.com/unicode-org/cldr-json/\(cldrVersion)/cldr-json"
    for (package, root) in [("cldr-annotations-full/annotations", "annotations"),
                            ("cldr-annotations-derived-full/annotationsDerived", "annotationsDerived")] {
        let url = "\(base)/\(package)/\(language)/annotations.json"
        let data = await fetch(url)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outer = json[root] as? [String: Any],
              let entries = outer["annotations"] as? [String: [String: [String]]]
        else { fail("can't read \(url)") }
        for (emoji, entry) in entries {
            guard let name = entry["tts"]?.first.map(clean), !name.isEmpty else { continue }
            let keywords = (entry["default"] ?? []).map(clean).filter { !$0.isEmpty && $0 != name }
            result[emoji] = (name, keywords)
        }
    }
    return result
}

try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func write(_ lines: [String], to name: String) {
    if lines.count < minimumEmoji {
        fail("only \(lines.count) emoji in \(name)")
    }
    let url = output.appending(path: name)
    do {
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    } catch {
        fail("can't write \(url.path): \(error.localizedDescription)")
    }
    print("wrote \(url.path) (\(lines.count) emoji)")
}

let english = await annotations("en")
var lines: [String] = []
for (emoji, group) in emojis {
    guard let entry = english[key(emoji)] else {
        FileHandle.standardError.write("no English name for \(emoji); skipped\n".data(using: .utf8)!)
        continue
    }
    lines.append([emoji, group, entry.name, entry.keywords.joined(separator: "|")].joined(separator: "\t"))
}
write(lines, to: "emoji.tsv")

for language in languages {
    let names = await annotations(language)
    let lines = emojis.compactMap { emoji, _ in
        names[key(emoji)].map { [emoji, $0.name, $0.keywords.joined(separator: "|")].joined(separator: "\t") }
    }
    write(lines, to: "\(language).tsv")
}
