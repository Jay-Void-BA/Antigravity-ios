//
//  MarkdownView.swift
//  Antigravity for iOS — Native SwiftUI Markdown renderer with fenced code cards & copy
//

import SwiftUI

struct MarkdownView: View {
    let text: String
    var fontScale: Double = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parseSegments(text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let md):
                    proseBlock(md)
                case .code(let lang, let code):
                    CodeBlockCard(language: lang, code: code, fontScale: fontScale)
                case .quote(let body):
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.65))
                            .frame(width: 3)
                        proseBlock(body)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                case .heading(let level, let title):
                    Text(inlineAttributed(title))
                        .font(.system(size: headingSize(level) * fontScale, weight: .semibold))
                        .textSelection(.enabled)
                        .padding(.top, level == 1 ? 6 : 3)
                case .divider:
                    Divider().padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func proseBlock(_ md: String) -> some View {
        Text(inlineAttributed(md))
            .font(.system(size: 15.5 * fontScale))
            .lineSpacing(3.5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 20
        case 2: return 18
        case 3: return 16.5
        default: return 15.5
        }
    }

    private func inlineAttributed(_ input: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: input, options: options)) ?? AttributedString(input)
    }

    private enum Segment {
        case prose(String)
        case code(language: String, content: String)
        case quote(String)
        case heading(level: Int, text: String)
        case divider
    }

    private func parseSegments(_ raw: String) -> [Segment] {
        var result: [Segment] = []
        let lines = raw.components(separatedBy: "\n")
        var idx = 0
        var proseBuffer: [String] = []

        func flushProse() {
            let joined = proseBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { result.append(.prose(joined)) }
            proseBuffer.removeAll()
        }

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushProse()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count && !lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                result.append(.code(language: lang, content: codeLines.joined(separator: "\n")))
                idx += 1
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushProse()
                result.append(.divider)
                idx += 1
                continue
            }

            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                if hashes.count <= 4, trimmed.dropFirst(hashes.count).hasPrefix(" ") {
                    flushProse()
                    let title = String(trimmed.dropFirst(hashes.count + 1))
                    result.append(.heading(level: hashes.count, text: title))
                    idx += 1
                    continue
                }
            }

            if trimmed.hasPrefix("> ") {
                flushProse()
                var qLines: [String] = []
                while idx < lines.count && lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("> ") {
                    qLines.append(String(lines[idx].trimmingCharacters(in: .whitespaces).dropFirst(2)))
                    idx += 1
                }
                result.append(.quote(qLines.joined(separator: "\n")))
                continue
            }

            proseBuffer.append(line)
            idx += 1
        }
        flushProse()
        return result
    }
}

private struct CodeBlockCard: View {
    let language: String
    let code: String
    let fontScale: Double
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13 * fontScale, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(ChatColors.codeBg)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(ChatColors.toolBorder, lineWidth: 0.75)
        )
    }
}
