//
//  MarkdownView.swift
//  Antigravity for iOS — Native SwiftUI Markdown renderer with fenced code cards & copy
//

import SwiftUI

struct MarkdownView: View, Equatable {
    @ScaledMetric(relativeTo: .body) private var bodySize = 15.5

    let text: String
    var fontScale: Double = 1.0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.fontScale == rhs.fontScale
    }

    var body: some View {
        let blocks = MarkdownBlock.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let md):
                    proseBlock(md)
                case .code(let lang, let code):
                    CodeBlockCard(language: lang, code: code, fontScale: fontScale)
                        .equatable()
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
            .font(.system(size: bodySize * fontScale))
            .lineSpacing(3.5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return bodySize * (20 / 15.5)
        case 2: return bodySize * (18 / 15.5)
        case 3: return bodySize * (16.5 / 15.5)
        default: return bodySize
        }
    }

    private final class CachedAttributedString {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let inlineCache: NSCache<NSString, CachedAttributedString> = {
        let cache = NSCache<NSString, CachedAttributedString>()
        cache.countLimit = 256
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    private static let markdownOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    private static func hasPotentialInlineSyntax(_ input: String) -> Bool {
        for byte in input.utf8 {
            switch byte {
            case 0x2A, 0x5F, 0x60, 0x5B, 0x5D, 0x7E, 0x5C, 0x3C, 0x26, 0x3A, 0x2E:
                // * _ ` [ ] ~ \ < & : .
                return true
            default:
                continue
            }
        }
        return false
    }

    private func inlineAttributed(_ input: String) -> AttributedString {
        if !Self.hasPotentialInlineSyntax(input) {
            return AttributedString(input)
        }
        let key = input as NSString
        if let cached = Self.inlineCache.object(forKey: key) {
            return cached.value
        }
        let parsed = (try? AttributedString(markdown: input, options: Self.markdownOptions)) ?? AttributedString(input)
        let cost = input.utf8.count
        if cost <= 64 * 1024 {
            Self.inlineCache.setObject(CachedAttributedString(parsed), forKey: key, cost: cost)
        }
        return parsed
    }
}

private struct CodeBlockCard: View, Equatable {
    let language: String
    let code: String
    let fontScale: Double
    @ScaledMetric(relativeTo: .callout) private var codeSize = 13.0
    @State private var copied = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.language == rhs.language && lhs.code == rhs.code && lhs.fontScale == rhs.fontScale
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption.monospaced().weight(.semibold))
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
                    .font(.caption.weight(.medium))
                    .foregroundStyle(copied ? .green : .secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: codeSize * fontScale, design: .monospaced))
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
