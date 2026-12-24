import NightKit
import PhotosUI
import SwiftUI

struct Composer: View {
    @Environment(Model.self) private var model
    @FocusState private var focused: Bool
    @State private var recorder = Recorder()
    @State private var writing = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickPhotos = false
    @State private var pickFiles = false
    @State private var camera = false
    let talk: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            if model.editing != nil {
                HStack {
                    Label("Editing. What comes after it is replaced.", systemImage: "pencil")
                    Spacer()
                    Button("Cancel") { model.cancelEdit() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if !model.attachments.isEmpty { files }
            if recorder.recording || writing {
                listening
            } else {
                TextField("Ask anything", text: $model.draft, axis: .vertical).lineLimit(1...8).focused($focused)
                buttons
            }
        }
        .padding(14)
        .background(Look.card, in: .rect(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).stroke(Look.line) }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .photosPicker(isPresented: $pickPhotos, selection: $photos, maxSelectionCount: 5, matching: .images)
        .onChange(of: photos) { _, chosen in
            guard !chosen.isEmpty else { return }
            photos = []
            Task {
                for item in chosen {
                    if let data = try? await item.loadTransferable(type: Data.self), let picture = UIImage(data: data) {
                        model.add(picture: picture)
                    } else { model.problem = "I couldn't open that photo." }
                }
            }
        }
        .fileImporter(isPresented: $pickFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls { copy(url) }
        }
        .fullScreenCover(isPresented: $camera) {
            CameraView { model.add(picture: $0) }.ignoresSafeArea()
        }
        .onDisappear { recorder.close() }
        .onChange(of: model.editing) { _, now in if now != nil { focused = true } }
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Files", systemImage: "folder") { pickFiles = true }
                Button("Photos", systemImage: "photo") { pickPhotos = true }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Camera", systemImage: "camera") { camera = true }
                }
            } label: { icon("plus") }
            .accessibilityLabel("Add a photo or file")
            Menu {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Button { model.mode = mode } label: {
                        Text(mode.name)
                        Text(mode.hint)
                        if mode == model.mode { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(model.mode.name).font(.subheadline)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 36)
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("Who answers: \(model.mode.name)")
            Spacer()
            if model.busy {
                round("Stop", icon: "stop.fill") { Task { await model.stop() } }
            } else {
                Button(action: record) { icon("mic") }.accessibilityLabel("Dictate")
                if model.draft.isEmpty && model.attachments.isEmpty {
                    round("Talk", icon: "waveform", action: talk)
                } else {
                    round("Send", icon: "arrow.up") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await model.send() }
                    }
                    .disabled(!model.canSend)
                    .opacity(model.canSend ? 1 : 0.4)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private var listening: some View {
        HStack(spacing: 14) {
            if writing {
                ProgressView()
                Text("Writing it down…").foregroundStyle(.secondary)
                Spacer()
            } else {
                Button { recorder.close() } label: { icon("xmark") }.accessibilityLabel("Cancel")
                Capsule().fill(Look.gold).frame(width: 12 + 110 * recorder.level, height: 6)
                    .animation(.easeOut(duration: 0.12), value: recorder.level)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Text(Duration.seconds(recorder.seconds).formatted(.time(pattern: .minuteSecond))).monospacedDigit().foregroundStyle(.secondary)
                round("Done", icon: "checkmark", action: finish)
            }
        }
        .foregroundStyle(.primary)
        .frame(minHeight: 44)
    }

    private var files: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(model.attachments) { one in
                    ZStack {
                        if let picture = one.picture {
                            Image(uiImage: picture).resizable().scaledToFill()
                        } else {
                            VStack(spacing: 4) {
                                Image(systemName: "doc.text")
                                Text(one.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .padding(6)
                        }
                        if one.file == nil { Color.black.opacity(0.35).overlay { ProgressView().tint(.white) } }
                    }
                    .frame(width: 76, height: 76)
                    .background(Look.bubble)
                    .clipShape(.rect(cornerRadius: 14))
                    .overlay(alignment: .topTrailing) {
                        Button { model.attachments.removeAll { $0.id == one.id } } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("Remove \(one.name)")
                    }
                }
            }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 18, weight: .medium)).frame(width: 38, height: 38).contentShape(Circle())
    }

    private func round(_ name: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .bold)).foregroundStyle(Look.page)
                .frame(width: 38, height: 38).background(Look.gold, in: .circle)
        }
        .accessibilityLabel(name)
    }

    private func record() {
        focused = false
        recorder.onPause = { if recorder.seconds >= Sound.longest { finish() } }
        Task {
            do { try await recorder.start() } catch { model.problem = error.localizedDescription }
        }
    }

    private func finish() {
        guard let api = model.api, recorder.recording else { return }
        let sound = recorder.stop()
        recorder.close()
        writing = true
        Task {
            defer { writing = false }
            do {
                let text = try await api.write(sound)
                if text.isEmpty { model.problem = "I heard nothing. Try again." }
                model.draft += (model.draft.isEmpty || text.isEmpty ? "" : " ") + text
            } catch { model.problem = (error as? ServerError)?.text ?? "I can't reach your server. Is Tailscale on?" }
        }
    }

    /// The Files app lends a file only for a moment, so it is copied first.
    private func copy(_ url: URL) {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let place = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: place)
            model.add(file: place)
        } catch { model.problem = "I couldn't open that file." }
    }
}

struct CameraView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let taken: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraView
        init(_ parent: CameraView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let picture = info[.originalImage] as? UIImage { parent.taken(picture) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
