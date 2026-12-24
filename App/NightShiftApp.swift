import NightKit
import SwiftUI

@main
struct NightShiftApp: App {
    @State private var model = Model()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.server == nil { ConnectView() } else { HomeView() }
            }
            .environment(model)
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
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

/// The first screen: connects the app to your server.
struct ConnectView: View {
    @Environment(Model.self) private var model
    @State private var address = ""
    @State private var key = ""
    @State private var typing = false
    @State private var busy = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "moon.fill").font(.system(size: 56)).foregroundStyle(Look.gold).accessibilityHidden(true)
            Text("Night Shift").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 12) {
                Label("Turn on Tailscale on this iPhone.", systemImage: "1.circle")
                Label("Scan the code from your server with the Camera app.", systemImage: "2.circle")
            }
            if typing {
                VStack(spacing: 10) {
                    TextField("Address", text: $address).keyboardType(.URL).textContentType(.URL)
                    SecureField("Key", text: $key)
                    Button(action: connect) {
                        Text(busy ? "Connecting…" : "Connect").frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || Server(address: address, key: key) == nil)
                }
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            } else {
                Button("Type it instead") { typing = true }
            }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.page)
    }

    private func connect() {
        guard let server = Server(address: address, key: key) else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await model.connect(server) } catch {
                model.problem = (error as? ServerError)?.text ?? "I can't reach your server. Is Tailscale on?"
            }
        }
    }
}
