import NightKit
import SwiftUI

/// The chat, with the list of chats behind it on the left.
struct HomeView: View {
    @Environment(Model.self) private var model
    @State private var open = false
    @State private var talking = false
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        GeometryReader { screen in
            let width = min(screen.size.width * 0.82, 340)
            let shift = min(max((open ? width : 0) + drag, 0), width)
            ZStack(alignment: .leading) {
                Sidebar { withAnimation(.snappy) { open = false } }
                    .frame(width: width)
                    .accessibilityHidden(!open)
                chat
                    .frame(width: screen.size.width)
                    .background(Look.page.ignoresSafeArea())
                    .overlay {
                        Color.black.opacity(0.25 * shift / width).ignoresSafeArea()
                            .allowsHitTesting(open)
                            .onTapGesture { withAnimation(.snappy) { open = false } }
                            .accessibilityHidden(true)
                    }
                    .offset(x: shift)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 20)
                            .updating($drag) { move, state, _ in
                                // From the left edge only, so tables and code can still be moved sideways.
                                guard open || move.startLocation.x < 30 else { return }
                                state = move.translation.width
                            }
                            .onEnded { move in
                                guard open || move.startLocation.x < 30 else { return }
                                withAnimation(.snappy) { open = (open ? width : 0) + move.predictedEndTranslation.width > width / 2 }
                            }
                    )
            }
        }
        .background(Look.card.ignoresSafeArea())
        .onChange(of: open) { _, now in
            if now {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                Task { await model.refresh() }
            }
        }
        .fullScreenCover(isPresented: $talking) { TalkView() }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            HStack {
                RoundButton("Chats", icon: "line.3.horizontal") { withAnimation(.snappy) { open = true } }
                Spacer()
                Text(model.title).font(.headline).lineLimit(1)
                Spacer()
                RoundButton("New chat", icon: "square.and.pencil") { model.newChat() }
                    .disabled(model.messages.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            ChatView()
            Composer { talking = true }
        }
    }
}

struct RoundButton: View {
    let name: String
    let icon: String
    let action: () -> Void

    init(_ name: String, icon: String, action: @escaping () -> Void) {
        (self.name, self.icon, self.action) = (name, icon, action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44).contentShape(Circle())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(name)
    }
}

struct Sidebar: View {
    @Environment(Model.self) private var model
    @State private var renaming: ChatSummary?
    @State private var name = ""
    @State private var leaving = false
    let close: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "moon.fill").foregroundStyle(Look.gold)
                Text("Night Shift").font(.title2.bold())
                Spacer()
                Menu {
                    Button("Disconnect this iPhone", systemImage: "wifi.slash", role: .destructive) { leaving = true }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("More")
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $model.search).autocorrectionDisabled()
            }
            .padding(10)
            .background(Look.bubble, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            List {
                ForEach(groups, id: \.name) { group in
                    Section(group.name) {
                        ForEach(group.chats) { chat in row(chat) }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await model.refresh() }
            .overlay {
                if model.chats.isEmpty {
                    Text(model.search.isEmpty ? "Your chats come here." : "Nothing found.").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: model.search) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { await model.refresh() }
        }
        .alert("Name of this chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { [renaming] in
                if let renaming { Task { await model.rename(renaming.id, to: name) } }
            }
        }
        .confirmationDialog("Disconnect this iPhone? Your chats stay on the server.", isPresented: $leaving, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { model.disconnect() }
        }
    }

    private func row(_ chat: ChatSummary) -> some View {
        Button {
            close()
            Task { await model.open(chat.id) }
        } label: {
            Text(chat.name).lineLimit(1).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .fontWeight(chat.id == model.chat ? .semibold : .regular)
        }
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.delete(chat.id) } }
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                name = chat.title
                renaming = chat
            }
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.delete(chat.id) } }
        }
    }

    private var groups: [(name: String, chats: [ChatSummary])] {
        let calendar = Calendar.current
        let week = calendar.date(byAdding: .day, value: -7, to: .now) ?? .now
        let named = Dictionary(grouping: model.chats) { chat -> Int in
            calendar.isDateInToday(chat.date) ? 0 : calendar.isDateInYesterday(chat.date) ? 1 : chat.date > week ? 2 : 3
        }
        return ["Today", "Yesterday", "This week", "Older"].enumerated().compactMap { place, name in
            named[place].map { (name, $0) }
        }
    }
}
