import AVFoundation
import NightKit
import SwiftUI
import VisionKit

@main
struct NightShiftApp: App {
    @State private var model = Model()

    var body: some Scene {
        WindowGroup {
            RootView().environment(model)
        }
    }
}

@MainActor @Observable
final class Model {
    /// The server this phone is connected to.
    private(set) var server: URL?
    /// The page to show. A new number loads it again.
    private(set) var page: URL?
    private(set) var load = 0
    /// Read from a code, and waiting for a yes.
    var offered: ServerLink?
    var unreachable = false
    var look: ColorScheme?

    init() {
        #if DEBUG
        // For the pictures that the build takes: any page, also on the Mac itself.
        if let demo = UserDefaults.standard.string(forKey: "demo"), let url = URL(string: demo) {
            server = url
            page = url
            return
        }
        #endif
        #if DEBUG
        offered = UserDefaults.standard.string(forKey: "offer").flatMap(ServerLink.init)
        #endif
        server = UserDefaults.standard.string(forKey: "server").flatMap(ServerLink.init)?.origin
        page = server
    }

    func offer(_ text: String) -> Bool {
        guard let link = ServerLink(text) else { return false }
        offered = link
        return true
    }

    func connect(_ link: ServerLink) {
        UserDefaults.standard.set(link.origin.absoluteString, forKey: "server")
        server = link.origin
        page = link.first
        unreachable = false
        load += 1
    }

    /// The sign-in code in a link works once, so a page that loaded is not asked for again.
    func loaded() {
        unreachable = false
        if page != server { page = server }
    }

    func retry() {
        unreachable = false
        load += 1
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: "server")
        server = nil
        page = nil
        unreachable = false
        look = nil
    }
}

struct RootView: View {
    @Environment(Model.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            Color("Launch").ignoresSafeArea()
            if let server = model.server, let page = model.page {
                // The web page keeps clear of the notch and the keyboard itself, as it does in Safari.
                WebView(server: server, page: page, model: model)
                    .id(model.load)
                    .ignoresSafeArea()
                if model.unreachable { UnreachableView() }
            } else {
                ConnectView()
            }
        }
        .preferredColorScheme(model.look)
        .onOpenURL { link in
            let taken = model.offer(link.absoluteString)
            #if DEBUG
            NSLog("NightShiftLink opened, taken: %d", taken ? 1 : 0)
            #endif
        }
        .alert(
            "Connect to this server?",
            isPresented: Binding(get: { model.offered != nil }, set: { if !$0 { model.offered = nil } }),
            presenting: model.offered
        ) { link in
            Button("Connect") { model.connect(link) }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text("\(link.origin.host() ?? "")\n\nOnly say yes to your own server.")
        }
    }
}

/// Flat, in the colour of the text, like the Windows app.
struct FlatButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(Color("Launch"))
            .background(Color.primary, in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The first screen: connects the app to your server, once.
struct ConnectView: View {
    @Environment(Model.self) private var model
    @State private var scanning = false
    @State private var scanned = ""
    @State private var typed = ""
    @State private var problem = ""

    private var canScan: Bool { DataScannerViewController.isSupported }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                Image("Cat")
                    .interpolation(.none).resizable().frame(width: 120, height: 120)
                    .clipShape(.rect(cornerRadius: 27)).accessibilityHidden(true)
                    .padding(.top, 60)
                VStack(spacing: 6) {
                    Text("Night Shift").font(.largeTitle.bold())
                    Text("Connect it to your server. You do this once.").foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 18) {
                    step(1, "Turn on Tailscale on this iPhone")
                    step(2, "On your server, type", code: "nightpair")
                    step(3, "Scan the code it shows")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 22))
                if canScan {
                    Button("Scan the code", action: scan)
                    .buttonStyle(FlatButton())
                }
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Or paste the link or address", text: $typed)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit(open)
                        .padding(15)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
                    if !problem.isEmpty {
                        Label(problem, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        // The question comes after the camera has closed.
        .sheet(isPresented: $scanning, onDismiss: { _ = model.offer(scanned) }) {
            Scanner { text in
                guard ServerLink(text) != nil else { return }
                scanned = text
                scanning = false
            }
            .ignoresSafeArea()
        }
    }

    private func step(_ number: Int, _ text: String, code: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)").font(.headline).foregroundStyle(.tint).frame(width: 16)
            Text(text) + Text(code.map { " " + $0 } ?? "").font(.system(.body, design: .monospaced)).bold()
        }
    }

    private func scan() {
        problem = ""
        scanned = ""
        Task {
            if await AVCaptureDevice.requestAccess(for: .video) {
                scanning = true
            } else {
                problem = "Allow the camera in Settings, or paste the link."
            }
        }
    }

    private func open() {
        problem = model.offer(typed) ? "" : "That is not your server. The address ends in .ts.net"
    }
}

/// Shown over the page when the server does not answer.
struct UnreachableView: View {
    @Environment(Model.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Can't reach your server").font(.title2.bold())
            Text("Is Tailscale on? Is the server on?").foregroundStyle(.secondary)
            Button("Try again") { model.retry() }.buttonStyle(FlatButton())
            Button("Connect again") { model.forget() }
        }
        .multilineTextAlignment(.center)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color("Launch").ignoresSafeArea())
    }
}

/// The camera, reading the code on your screen.
struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task { @MainActor in try? scanner.startScanning() }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                if let text = code.payloadStringValue { found(text) }
            }
        }
    }
}
