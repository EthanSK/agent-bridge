//
//  DashboardComponents.swift
//  Agent Bridge menu-bar app
//
//  Small SwiftUI pieces shared by every dashboard page: the page header with
//  its Refresh button, the "Live check" / "From this Mac's log" source tags,
//  status labels, fact rows, empty states and copy-a-command chips.
//
//  Accessibility rules every piece follows:
//    * State is never shown by colour alone: each status has a distinct
//      symbol shape AND words. Where the words are next to the symbol, the
//      symbol is hidden from VoiceOver so it isn't read twice.
//    * Rows that belong together are combined into one VoiceOver element.
//    * Only system colours, so light/dark mode and Increase Contrast work.
//

import AppKit
import SwiftUI

typealias DashCopy = Copy.Dashboard

// MARK: - Tone colours

extension StatusRow.Tone {
    /// System colours for each tone (same roles as the menu's icons).
    var color: Color {
        switch self {
        case .good: return Color(nsColor: .systemGreen)
        case .bad: return Color(nsColor: .systemRed)
        case .warning: return Color(nsColor: .systemOrange)
        case .neutral: return .primary
        case .muted: return .secondary
        }
    }
}

// MARK: - Page header

/// Title + subtitle on the left, refresh state and the Refresh button on the
/// right. ⌘R lives in the main menu (View ▸ Refresh) so it works from every
/// page; the button doesn't register its own shortcut to avoid a duplicate.
struct DashboardPageHeader: View {
    let title: String
    var subtitle: String?
    @ObservedObject var store: DashboardStore

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            if store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Copy.refreshing)
            }
            Button {
                store.refreshAll()
            } label: {
                Label(Copy.refresh, systemImage: "arrow.clockwise")
            }
            .disabled(store.isRefreshing)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }
}

// MARK: - Source tags

/// Says where a block's numbers come from. "Live check" = the probe that
/// just ran; "From this Mac's log" = recorded history. Never mixed.
struct SourceTag: View {
    enum Kind { case live, log }
    let kind: Kind

    var body: some View {
        Label(kind == .live ? DashCopy.sourceLive : DashCopy.sourceLog,
              systemImage: kind == .live ? "dot.radiowaves.left.and.right" : "doc.text")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }
}

/// GroupBox with a headline title and an optional source tag on the right.
struct DashboardBox<Content: View>: View {
    let title: String
    var source: SourceTag.Kind?
    @ViewBuilder var content: () -> Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            HStack {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let source { SourceTag(kind: source) }
            }
        }
    }
}

// MARK: - Status label

/// Symbol + words. The words carry the state, so the symbol is decorative
/// for VoiceOver.
struct StatusLabel: View {
    let text: String
    let symbol: String
    let tone: StatusRow.Tone

    init(_ text: String, symbol: String, tone: StatusRow.Tone) {
        self.text = text
        self.symbol = symbol
        self.tone = tone
    }

    init(_ presentation: EventPresentation) {
        self.init(presentation.step, symbol: presentation.symbol, tone: presentation.tone)
    }

    init(_ row: StatusRow) {
        self.init(row.title, symbol: row.symbol, tone: row.tone)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(tone.color)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A menu-style StatusRow (title + second line) for live sections.
struct StatusRowView: View {
    let row: StatusRow

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: row.symbol)
                .foregroundStyle(row.tone.color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                if let detail = row.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Facts

/// "Label ……… value" row. Value text is selectable so it can be copied.
struct FactRow: View {
    let label: String
    let value: String
    var muted = false

    init(_ label: String, _ value: String, muted: Bool = false) {
        self.label = label
        self.value = value
        self.muted = muted
    }

    var body: some View {
        LabeledContent(label) {
            Text(value)
                .foregroundStyle(muted ? .secondary : .primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}

/// A big number with a caption, for the Overview and Codex totals.
struct StatTile: View {
    let value: String
    let caption: String
    var detail: String?
    var symbol: String?
    var tone: StatusRow.Tone = .neutral

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(tone.color)
                        .accessibilityHidden(true)
                }
                Text(value)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
            }
            Text(caption)
                .font(.callout)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Empty state

struct EmptyStateView: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Copy-a-command chip

/// Shows a CLI command with a Copy button. This is how the dashboard points
/// at features it deliberately doesn't run itself (remote commands, sends,
/// pairing, settings): copying text runs nothing.
struct CommandChip: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 6) {
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Button {
                copy()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .frame(width: 14)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? DashCopy.copied : DashCopy.copyCommand(command))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        copied = true
        // Put the copy icon back after a moment; purely visual.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}

// MARK: - Helpers

enum ShellQuote {
    /// Device names are shown inside copyable commands. Plain names are left
    /// as they are; anything with other characters is single-quoted so the
    /// copied command can't be split or expanded by the shell.
    static func argument(_ value: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-/")
        if !value.isEmpty, value.unicodeScalars.allSatisfy({ plain.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Filter "token" shown when a page is narrowed to one device.
struct DeviceFilterToken: View {
    let name: String
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "desktopcomputer")
                .accessibilityHidden(true)
            Text(DashCopy.onlyDevice(name))
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(DashCopy.clearDeviceFilter)
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
        .accessibilityElement(children: .contain)
    }
}

/// Simple search field (`.searchable` needs a toolbar this window doesn't use).
struct FilterField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(DashCopy.clearSearch)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        .frame(maxWidth: 240)
    }
}
