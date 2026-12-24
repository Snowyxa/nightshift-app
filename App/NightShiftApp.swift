import NightKit
import SwiftUI

@main
struct NightShiftApp: App {
    @State private var model = Model()
    @AppStorage("look") private var look = "system"
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.server == nil || Demo.screen == "connect" { ConnectView() } else { HomeView() }
            }
            .environment(model)
            .preferredColorScheme(look == "light" ? .light : look == "dark" ? .dark : nil)
            .alert("Sorry", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
                Button("OK") {}
            } message: { Text(model.problem ?? "") }
            .onOpenURL { link in
                guard let server = Server(link: link) else { return }
                Task {
                    do { try await model.connect(server) } catch {
                        model.problem = "I can't reach your server. Turn on Tailscale and scan the code again."
                    }
                }
            }
            .onChange(of: phase) { _, now in
                if now == .active { Task { await model.wake() } }
            }
            .task { await model.refresh() }
        }
    }
}

enum Look {
    static let page = Color("Launch")
    static let card = Color(light: 0xFFFFFF, dark: 0x1C2030)
    static let bubble = Color(light: 0xEFECE4, dark: 0x262B3D)
    static let line = Color(light: 0xE2DED3, dark: 0x2E3448)
    static let gold = Color.accentColor
    /// Brighter, for pictures only: too light to read as text on a light page.
    static let moon = Color(light: 0xE3A52B, dark: 0xF2C14E)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

/// The first screen: connects the app to your server, once.
struct ConnectView: View {
    @Environment(Model.self) private var model
    @AppStorage("address") private var address = ""
    @State private var busy = false
    @State private var problem = ""
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                Image(systemName: "moon.fill").font(.system(size: 60)).foregroundStyle(Look.moon).accessibilityHidden(true)
                    .padding(.top, 70)
                VStack(spacing: 6) {
                    Text("Night Shift").font(.system(.largeTitle, design: .serif).bold())
                    Text("Connect it to your server. You do this once.").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 18) {
                    step(1, "On your server, type", code: "nightapp")
                    step(2, "Turn on Tailscale on this iPhone")
                    step(3, "Type the address you see on the server")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(Look.card, in: .rect(cornerRadius: 22))
                VStack(alignment: .leading, spacing: 12) {
                    TextField("server.name.ts.net", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).focused($focused).onSubmit(connect)
                        .padding(15)
                        .background(Look.card, in: .rect(cornerRadius: 16))
                        .overlay { RoundedRectangle(cornerRadius: 16).stroke(Look.line) }
                        .accessibilityLabel("Address of your server")
                    if !problem.isEmpty {
                        Label(problem, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button(action: connect) {
                        Group { if busy { ProgressView().tint(Look.page) } else { Text("Connect").fontWeight(.semibold) } }
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(Look.page)
                            .background(Look.gold, in: .rect(cornerRadius: 16))
                    }
                    .disabled(busy || Server.address(address) == nil)
                    .opacity(Server.address(address) == nil ? 0.45 : 1)
                }
            }
            .padding(.horizontal, 26)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Look.page)
    }

    private func step(_ number: Int, _ text: String, code: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)").font(.headline).foregroundStyle(Look.gold).frame(width: 16)
            Text(text) + Text(code.map { " " + $0 } ?? "").font(.system(.body, design: .monospaced)).bold()
        }
    }

    private func connect() {
        guard !busy, let place = Server.address(address) else { return }
        focused = false
        busy = true
        problem = ""
        Task {
            defer { busy = false }
            do { try await model.connect(try await API.pair(place)) } catch {
                problem = (error as? ServerError)?.text ?? "I can't reach your server. Check the address, and that Tailscale is on."
            }
        }
    }
}
