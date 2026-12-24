import NightKit
import SwiftUI

struct SettingsView: View {
    @Environment(Model.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("look") private var look = "system"
    @AppStorage("speed") private var speed = 1.0
    @State private var status: Status? = Demo.on ? Demo.status : nil
    @State private var problem = ""
    @State private var checking = false
    @State private var leaving = false
    @State private var clearing = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Group {
                Section("Your server") {
                    line(status?.server ?? model.server?.url.host() ?? "Server", good: status != nil,
                         text: status != nil ? "Connected" : checking ? "Checking…" : "Not reachable")
                    if let status {
                        line("Qwen", good: status.qwen, text: status.qwen ? "Ready" : "Off, starts when needed")
                        line("Claude", good: status.claude, text: status.claude ? "Installed" : "Not installed")
                        line("Speech", good: status.speech, text: status.speech ? "Ready" : "Off")
                    } else if !problem.isEmpty {
                        Text(problem).foregroundStyle(.secondary)
                        Button("Try again") { Task { await check() } }
                    }
                }
                Section {
                    Picker("Who answers", selection: $model.mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                } footer: {
                    Text(model.mode == .auto ? "Easy questions go to Qwen, which is free. Hard ones, photos and PDFs go to Claude." : model.mode.hint)
                }
                if let status, status.week_qwen + status.week_claude > 0 {
                    Section("Answers this week") {
                        LabeledContent("Qwen, free", value: "\(status.week_qwen)")
                        LabeledContent("Claude", value: "\(status.week_claude)")
                    }
                }
                Section("Look") {
                    Picker("Look", selection: $look) {
                        Text("iPhone").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    Picker("Speed", selection: $speed) {
                        Text("Slow").tag(0.85)
                        Text("Normal").tag(1.0)
                        Text("Fast").tag(1.12)
                    }
                    .pickerStyle(.segmented)
                } header: { Text("Speaking") } footer: {
                    Text("For a nicer voice: Settings → Accessibility → Read & Speak → Voices, and download an Enhanced one.")
                }
                Section {
                    Button("Delete all chats", role: .destructive) { clearing = true }
                    Button("Disconnect this iPhone", role: .destructive) { leaving = true }
                } footer: {
                    Text("Night Shift \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                }
                }
                .listRowBackground(Look.card)
            }
            .scrollContentBackground(.hidden)
            .background(Look.page)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await check() }
            .refreshable { await check() }
            .confirmationDialog("Delete all chats and their files? You can't undo this.", isPresented: $clearing, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { Task { await model.deleteAll(); await check() } }
            }
            .confirmationDialog("Disconnect this iPhone? Your chats stay on the server.", isPresented: $leaving, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    dismiss()
                    model.disconnect()
                }
            }
        }
    }

    private func line(_ name: String, good: Bool, text: String) -> some View {
        HStack {
            Text(name).lineLimit(1)
            Spacer()
            Text(text).foregroundStyle(.secondary)
            Image(systemName: good ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(good ? Color.green : .secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func check() async {
        guard let api = model.api else { return }
        checking = true
        defer { checking = false }
        do {
            status = try await api.status()
            problem = ""
        } catch {
            status = nil
            problem = (error as? ServerError)?.text ?? "Turn on Tailscale on this iPhone, and check that your server is on."
        }
    }
}
