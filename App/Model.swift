import NightKit
import SwiftUI

/// A file that is picked but not sent yet.
struct Attachment: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var picture: UIImage?
    var file: FileInfo?
}

@MainActor @Observable
final class Model {
    private(set) var server: Server? = Demo.on ? Demo.server : Vault.load()
    private(set) var chats: [ChatSummary] = []
    private(set) var messages: [Message] = []
    private(set) var chat = Model.newID()
    private(set) var title = ""
    private(set) var loading = false
    private(set) var sending = false
    var search = ""
    var draft = ""
    var attachments: [Attachment] = []
    var editing: Message?
    var problem: String?
    var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }

    private var following: Task<Void, Never>?
    private var pictures: [String: UIImage] = [:]

    var api: API? { Demo.on ? nil : server.map(API.init) }
    var busy: Bool { sending || messages.last?.isBusy == true }
    var uploading: Bool { attachments.contains { $0.file == nil } }
    var canSend: Bool {
        !busy && !uploading && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }

    init() {
        if Demo.on { (chats, messages, title) = (Demo.chats, Demo.messages, Demo.title) }
    }

    // The server

    func connect(_ new: Server) async throws {
        try await API(server: new).hello()
        Vault.save(new)
        server = new
        newChat()
        await refresh()
    }

    func disconnect() {
        Vault.save(nil)
        server = nil
        chats = []
        pictures = [:]
        newChat()
    }

    private func show(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        problem = error is URLError ? "I can't reach your server. Is Tailscale on?" : error.localizedDescription
    }

    // Chats

    func refresh() async {
        guard let api else { return }
        let words = search
        do {
            let found = try await api.chats(search: words)
            if words == search { chats = found }
        } catch { if chats.isEmpty { show(error) } }
    }

    func newChat() {
        following?.cancel()
        chat = Self.newID()
        title = ""
        messages = []
        editing = nil
        draft = ""
        attachments = []
    }

    func open(_ id: String) async {
        guard let api else { return }
        if id != chat {
            newChat()
            chat = id
            title = chats.first { $0.id == id }?.name ?? ""
            loading = true
        }
        defer { if chat == id { loading = false } }
        do {
            let found = try await api.chat(id)
            guard chat == id, !sending else { return }
            following?.cancel()
            messages = found.messages
            title = found.title
            follow()
        } catch { if chat == id { show(error) } }
    }

    /// Back from the lock screen: the connection was cut, the answer went on without us.
    func wake() async {
        guard server != nil else { return }
        if !messages.isEmpty, !sending { await open(chat) }
        await refresh()
    }

    func delete(_ id: String) async {
        guard let api else { return }
        do {
            try await api.delete(id)
            chats.removeAll { $0.id == id }
            if id == chat { newChat() }
        } catch { show(error) }
    }

    func deleteAll() async {
        guard let api else { return }
        do {
            try await api.deleteAll()
            chats = []
            newChat()
        } catch { show(error) }
    }

    func rename(_ id: String, to name: String) async {
        guard let api, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try await api.rename(id, to: name)
            if id == chat { title = name }
            await refresh()
        } catch { show(error) }
    }

    // Asking

    func send() async {
        guard canSend else { return }
        let (text, files, old) = (draft, attachments, editing)
        draft = ""
        attachments = []
        editing = nil
        if await !ask(text, files: files.compactMap(\.file?.id), replace: old?.id) {
            draft = text        // nothing you typed gets lost
            attachments = files
            editing = old
        }
    }

    @discardableResult
    func ask(_ text: String, files: [String] = [], replace: Int? = nil, mode: Mode? = nil) async -> Bool {
        guard let api, !busy else { return false }
        let id = chat
        sending = true
        defer { sending = false }
        do {
            let asked = try await api.ask(chat: id, text: text, files: files, mode: mode ?? self.mode, replace: replace)
            guard chat == id else { return true }
            if let replace { messages.removeAll { $0.id >= replace } }
            messages += [asked.question, asked.answer]
            follow()
            return true
        } catch {
            show(error)
            return false
        }
    }

    /// The same question again, for example to a smarter AI.
    func again(_ answer: Message, mode: Mode? = nil) async {
        guard let place = messages.firstIndex(of: answer),
              let question = messages[..<place].last(where: \.isUser) else { return }
        await ask(question.text, files: question.files.map(\.id), replace: question.id, mode: mode)
    }

    func edit(_ message: Message) {
        editing = message
        draft = message.text
        attachments = message.files.map { Attachment(name: $0.name, picture: pictures[$0.id], file: $0) }
    }

    func cancelEdit() {
        editing = nil
        draft = ""
        attachments = []
    }

    func stop() async {
        guard let api, let last = messages.last, last.isBusy else { return }
        do { try await api.stop(last.id) } catch { show(error) }
    }

    private func follow() {
        following?.cancel()
        guard let api, let answer = messages.last, answer.isBusy else { return }
        if let place = messages.indices.last { messages[place].text = "" }
        following = Task { [weak self] in
            var place = 0
            var misses = 0
            while !Task.isCancelled {
                do {
                    try await api.follow(answer.id, from: place) { piece in
                        guard !Task.isCancelled else { return }
                        misses = 0
                        place = piece.at ?? place
                        self?.take(piece, for: answer.id)
                    }
                    if self?.messages.last(where: { $0.id == answer.id })?.isBusy != true { return }
                } catch is CancellationError {
                    return
                } catch let error as ServerError {
                    self?.show(error)
                    return
                } catch {}
                misses += 1
                if misses == 5 { self?.problem = "I lost your server. I keep trying." }
                try? await Task.sleep(for: .seconds(min(misses, 5)))
            }
        }
    }

    private func take(_ piece: Piece, for id: Int) {
        guard let place = messages.lastIndex(where: { $0.id == id }) else { return }
        if let done = piece.message {
            messages[place] = done
            if let name = piece.title { title = name }
            Task {
                await refresh()
                try? await Task.sleep(for: .seconds(4))     // by then the chat has a better name
                await refresh()
                if let name = chats.first(where: { $0.id == chat })?.title { title = name }
            }
            return
        }
        messages[place].text += piece.add ?? ""
        messages[place].engine = piece.engine ?? messages[place].engine
        messages[place].note = piece.note
    }

    // Files

    func add(picture: UIImage) {
        // Claude looks at 1568 pixels at most; more only costs time.
        let scale = min(1, 1568 / max(picture.size.width * picture.scale, picture.size.height * picture.scale))
        let size = CGSize(width: picture.size.width * picture.scale * scale, height: picture.size.height * picture.scale * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in picture.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = small.jpegData(compressionQuality: 0.85) else { return }
        attach(name: "Photo.jpg", picture: small) { data }
    }

    func add(file: URL) {
        if Sound.isSound(file) {
            attach(name: file.deletingPathExtension().lastPathComponent + ".txt") { [api] in
                guard let api else { throw CancellationError() }
                let text = try await api.write(try await Sound.read(file))
                guard !text.isEmpty else { throw ServerError(status: 0, text: "I heard no words in this recording.") }
                return Data("What is said in the recording \(file.lastPathComponent):\n\n\(text)".utf8)
            }
        } else if let picture = UIImage(contentsOfFile: file.path) {
            add(picture: picture)
        } else {
            attach(name: file.lastPathComponent) {
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 25_000_000 else { throw ServerError(status: 413, text: "This file is too big. 25 MB is the most.") }
                return try Data(contentsOf: file)
            }
        }
    }

    private func attach(name: String, picture: UIImage? = nil, data: @escaping () async throws -> Data) {
        guard let api else { return }
        guard attachments.count < 10 else { return problem = "Ten files at a time is the most." }
        let new = Attachment(name: name, picture: picture)
        attachments.append(new)
        Task {
            do {
                let file = try await api.upload(try await data(), name: name)
                if let picture { pictures[file.id] = picture }
                if let place = attachments.firstIndex(where: { $0.id == new.id }) { attachments[place].file = file }
            } catch {
                attachments.removeAll { $0.id == new.id }
                show(error)
            }
        }
    }

    func picture(_ file: FileInfo) async -> UIImage? {
        if let known = pictures[file.id] { return known }
        guard let api, let data = try? await api.file(file.id), let picture = UIImage(data: data) else { return nil }
        pictures[file.id] = picture
        return picture
    }
}
