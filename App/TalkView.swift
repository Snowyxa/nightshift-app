import NightKit
import SwiftUI

/// A spoken conversation: you talk, it answers aloud, and listens again.
struct TalkView: View {
    enum Step { case listening, thinking, speaking }

    @Environment(Model.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = Recorder()
    @State private var reader = Reader()
    @State private var step = Step.listening
    @State private var said = ""
    @State private var problem = ""
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Button(action: tap) {
                Image(systemName: "moon.fill").font(.system(size: 90)).foregroundStyle(Look.moon)
                    .scaleEffect(1 + (step == .listening ? recorder.level * 0.5 : 0))
                    .opacity(step == .thinking ? 0.5 : 1)
                    .animation(.easeOut(duration: 0.15), value: recorder.level)
                    .frame(width: 220, height: 220)
                    .background(Look.card, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(hint)
            Text(title).font(.title2.bold())
            Text(problem.isEmpty ? (said.isEmpty ? hint : said) : problem)
                .foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(4)
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title2.weight(.semibold)).frame(width: 64, height: 64).background(Look.card, in: .circle)
            }
            .foregroundStyle(.primary)
            .accessibilityLabel("Stop talking")
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.page.ignoresSafeArea())
        .onAppear {
            if Demo.on { return }
            UIApplication.shared.isIdleTimerDisabled = true
            listen()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            work?.cancel()
            reader.stop()
            recorder.close()
        }
    }

    private var title: String {
        switch step {
        case .listening: recorder.recording ? "I'm listening" : "Tap to talk"
        case .thinking: "One moment"
        case .speaking: "Night Shift"
        }
    }

    private var hint: String {
        switch step {
        case .listening: "Just talk. I answer when you stop."
        case .thinking: "Tap to stop."
        case .speaking: "Tap to talk again."
        }
    }

    private func tap() {
        switch step {
        case .listening: recorder.recording ? answer() : listen()
        case .thinking:
            Task { await model.stop() }
            listen()
        case .speaking: listen()
        }
    }

    private func listen() {
        work?.cancel()
        reader.stop()
        step = .listening
        recorder.onPause = { answer() }
        work = Task {
            do {
                try await recorder.start()
                problem = ""
            } catch { problem = error.localizedDescription }
        }
    }

    private func answer() {
        guard recorder.recording, let api = model.api else { return }
        let sound = recorder.stop()
        step = .thinking
        said = ""
        work = Task {
            do {
                let text = try await api.write(sound)
                if Task.isCancelled { return }
                guard !text.isEmpty else { return listen() }
                said = text
                guard await model.ask(text) else { return dismiss() }
                while model.busy, !Task.isCancelled { try await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled, let last = model.messages.last, !last.isUser else { return }
                step = .speaking
                said = ""
                await reader.read(Markdown.spoken(last.text.isEmpty ? last.error : last.text))
                if !Task.isCancelled { listen() }
            } catch {
                if Task.isCancelled { return }
                step = .listening
                problem = (error as? ServerError)?.text ?? "I can't reach your server. Is Tailscale on?"
            }
        }
    }
}
