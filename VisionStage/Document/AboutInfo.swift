//
//  AboutInfo.swift
//  VisionStage
//
//  What the About sheet and the Mac About panel show (CONTENT-01): the version and build from
//  Info.plist and the bundled Acknowledgements.md (C1-01) as plain text. UI-free.
//

import Foundation

nonisolated enum AboutInfo {
    static let appName = "VisionStage"

    /// "0.1.0 (1)": `CFBundleShortVersionString` and `CFBundleVersion`.
    static func versionText(bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    /// The bundled acknowledgements as plain text, or nil if the file is missing.
    static func acknowledgements(bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: "Acknowledgements", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return plainText(fromMarkdown: markdown)
    }

    /// Acknowledgements.md as plain text: headings without their `#`, code fences removed (the
    /// licence texts stay verbatim), and the maintainers' paragraph left out.
    static func plainText(fromMarkdown markdown: String) -> String {
        var lines: [String] = []
        var skippingParagraph = false
        for line in markdown.components(separatedBy: .newlines) {
            if line.hasPrefix("Maintainers:") { skippingParagraph = true }
            if skippingParagraph {
                if line.trimmingCharacters(in: .whitespaces).isEmpty { skippingParagraph = false }
                continue
            }
            if line.hasPrefix("```") { continue }
            if line.hasPrefix("#") {
                lines.append(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces))
            } else {
                lines.append(line)
            }
        }
        var text = lines.joined(separator: "\n")
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
