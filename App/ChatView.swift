import NightKit
import SwiftUI

struct ChatView: View {
    @Environment(Model.self) private var model
    let talk: () -> Void

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                // Not lazy: that guesses heights wrong, and then the newest answer is out of sight.
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(model.messages) { message in
                        if message.isUser { QuestionView(message: message) } else { AnswerView(message: message) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages.last?.id) { withAnimation { scroll.scrollTo("end", anchor: .bottom) } }
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if model.loading {
                ProgressView()
            } else if model.messages.isEmpty {
                VStack(spacing: 26) {
                    VStack(spacing: 14) {
                        Image(systemName: "moon.fill").font(.system(size: 40)).foregroundStyle(Look.moon).accessibilityHidden(true)
                        Text(hello).font(.system(.title, design: .serif))
                    }
                    VStack(spacing: 10) {
                        starter("Talk with me", icon: "waveform", action: talk)
                        starter("What's the weather today?", icon: "cloud.sun") { ask("What's the weather today where I live? Ask me where if you don't know.") }
                        starter("Help me write a message", icon: "pencil.line") { ask("Help me write a message. Ask me who it is for and what I want to say.") }
                    }
                    .padding(.horizontal, 40)
                }
            }
        }
    }

    private func ask(_ text: String) { Task { await model.ask(text) } }

    private func starter(_ text: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Look.moon).frame(width: 28)
                Text(text)
            }
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).padding(.horizontal, 14)
                .background(Look.card, in: .rect(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).stroke(Look.line) }
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
    }

    private var hello: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        case 18..<23: "Good evening"
        default: "Still up?"
        }
    }
}

struct QuestionView: View {
    @Environment(Model.self) private var model
    let message: Message

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(message.files) { FileView(file: $0) }
            if !message.text.isEmpty {
                Text(message.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Look.bubble, in: .rect(cornerRadius: 20))
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                        Button("Edit", systemImage: "pencil") { model.edit(message) }.disabled(model.busy)
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 44)
    }
}

struct FileView: View {
    @Environment(Model.self) private var model
    @State private var picture: UIImage?
    let file: FileInfo

    var body: some View {
        if file.isImage {
            Group {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    Look.bubble.overlay { ProgressView() }
                }
            }
            .frame(width: 200, height: 200)
            .clipShape(.rect(cornerRadius: 18))
            .accessibilityLabel("Photo")
            .task { picture = await model.picture(file) }
        } else {
            Label(file.name, systemImage: "doc.text").lineLimit(1).font(.subheadline)
                .padding(12)
                .background(Look.card, in: .rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).stroke(Look.line) }
        }
    }
}

struct AnswerView: View {
    @Environment(Model.self) private var model
    @State private var copied = false
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !message.text.isEmpty { MarkdownView(text: message.text) }
            if message.isBusy {
                Working(note: message.note ?? "")
            } else {
                if !message.error.isEmpty {
                    Label(message.error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if !message.text.isEmpty {
                small(copied ? "Copied" : "Copy", icon: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = message.text
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                ShareLink(item: message.text) { icon("square.and.arrow.up") }.accessibilityLabel("Share")
            }
            Menu {
                Button("Try again", systemImage: "arrow.clockwise") { Task { await model.again(message) } }
                Button("Ask Claude", systemImage: "sparkles") { Task { await model.again(message, mode: .claude) } }
                Button("Ask Claude Opus", systemImage: "brain") { Task { await model.again(message, mode: .opus) } }
            } label: { icon("arrow.clockwise") }
            .accessibilityLabel("Try again")
            .disabled(model.busy || message.id != model.messages.last?.id)
            Spacer()
            Text(message.status == "stopped" ? "Stopped" : message.engineName).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.leading, -10)
        .buttonStyle(.plain)
    }

    private func small(_ name: String, icon name2: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(name2) }.accessibilityLabel(name)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 40, height: 36).contentShape(Rectangle())
    }
}

/// A small moon that breathes, with what the AI is doing.
struct Working: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var bright = false
    let note: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "moon.fill").foregroundStyle(Look.moon).opacity(bright || calm ? 1 : 0.35)
            if !note.isEmpty { Text(note + "…").foregroundStyle(.secondary) }
        }
        .font(.subheadline)
        .onAppear { withAnimation(calm ? nil : .easeInOut(duration: 0.9).repeatForever()) { bright = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.isEmpty ? "Writing" : note)
    }
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in draw(block) }
        }
        .textSelection(.enabled)
        .lineSpacing(4)
    }

    @ViewBuilder private func draw(_ block: Block) -> some View {
        switch block {
        case .text(let text): Text(inline(text))
        case .heading(let level, let text):
            Text(inline(text)).font(level < 3 ? .title3.bold() : .headline).padding(.top, 4).accessibilityAddTraits(.isHeader)
        case .item(let depth, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(inline(text))
            }
            .padding(.leading, CGFloat(depth) * 18)
        case .code(let language, let text): CodeView(language: language, text: text)
        case .quote(let text):
            Text(inline(text)).foregroundStyle(.secondary).padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(Look.gold).frame(width: 3) }
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { place, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(inline(cell)).fontWeight(place == 0 ? .semibold : .regular).frame(maxWidth: 220, alignment: .leading)
                            }
                        }
                        if place < rows.count - 1 { Divider() }
                    }
                }
                .font(.subheadline)
                .padding(14)
            }
            .background(Look.card, in: .rect(cornerRadius: 14))
        case .line: Divider()
        }
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

struct CodeView: View {
    @State private var copied = false
    let language: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Code" : language).foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.string = text
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.system(.footnote, design: .monospaced)).padding(14)
            }
        }
        .background(Look.card, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Look.line) }
    }
}
