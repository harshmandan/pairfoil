//
//  MessagesPane.swift
//  Pairfoil
//

import SwiftUI
import UniformTypeIdentifiers

struct MessagesPane: View {
    @Bindable var device: DeviceViewModel
    /// Opens on a new message, for design snapshots.
    var startsComposing = false
    private static let draftTag = MessagesState.draftTag
    private var state: MessagesState { device.messages }
    /// True while the empty page is waiting on the phone's conversations.
    @State private var isSyncing = true
    @State private var syncAttempt = 0
    @Environment(\.isSidebarCollapsed) private var isSidebarCollapsed
    /// `.key` while this window is the key window of the active app: only
    /// then is the open conversation being read.
    @Environment(\.controlActiveState) private var controlActiveState

    private var filteredThreads: [SMSConversation] {
        let query = state.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return device.smsThreads }
        return device.smsThreads.filter {
            device.title(for: $0).localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)
                || $0.snippet.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectedThread: SMSConversation? {
        guard let selectedThreadId = state.selectedThreadId else { return nil }
        return device.smsThreads.first { $0.id == selectedThreadId }
    }

    var body: some View {
        if device.smsThreads.isEmpty {
            // Says that it's asking the phone, rather than claiming there are
            // no conversations while the first sync is still on its way.
            ContentUnavailableView {
                if isSyncing {
                    Label {
                        Text("Syncing Messages…")
                    } icon: {
                        ProgressView()
                            .controlSize(.large)
                    }
                } else {
                    Label("No Conversations", systemImage: "message")
                }
            } description: {
                Text(isSyncing
                     ? "Getting conversations from \(device.name)."
                     : "Nothing came back from \(device.name). Make sure KDE Connect has SMS permission on the phone.")
            } actions: {
                if !isSyncing {
                    Button("Sync Messages") { syncAttempt += 1 }
                }
            }
            .task(id: syncAttempt) {
                isSyncing = true
                // Only for the Sync button: connecting already asked, and
                // asking again here made the first sync arrive twice.
                if syncAttempt > 0 { device.refreshMessages() }
                // The phone doesn't say when it has nothing to send; after a
                // while with no conversations, stop waiting and say so.
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { isSyncing = false }
            }
        } else {
            // The divider stays where it was left, across visits and launches.
            SavedSplitView(autosaveName: "PairfoilMessagesSplit", leadingWidths: 240...340, trailingMinimumWidth: 320) {
                threadList
            } trailing: {
                Group {
                    if state.isComposing && state.selectedThreadId == Self.draftTag {
                        NewConversationView(device: device, onSent: { number in
                            state.pendingRecipient = number
                            selectPendingThread()
                        }, onCancel: cancelComposing)
                    } else if let selectedThread {
                        ConversationView(thread: selectedThread, device: device)
                            .id(selectedThread.id)
                    } else {
                        ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Each pane decides for itself how far up it reaches.
            .ignoresSafeArea(.container, edges: .top)
            .onAppear {
                // No request for every conversation here: the phone was asked
                // when it connected, and sends new texts as they arrive.
                showRequestedThread()
                // Back where it was left; the newest conversation only on a
                // first visit, or once the one left open has gone.
                if !device.smsThreads.contains(where: { $0.id == state.selectedThreadId }), !state.isComposing {
                    state.showUnchosen(device.smsThreads.first?.id)
                }
                if startsComposing { startComposing() }
                markSelectedThreadRead()
            }
            .onChange(of: state.selectedThreadId) {
                guard let selectedThreadId = state.selectedThreadId, selectedThreadId != Self.draftTag else { return }
                // Choosing a conversation leaves the new message.
                state.isComposing = false
                markSelectedThreadRead()
            }
            .task(id: state.selectedThreadId) {
                guard let selectedThreadId = state.selectedThreadId, selectedThreadId != Self.draftTag else { return }
                // Waits for the selection to settle, so arrowing through the
                // list asks the phone only for the thread it stops on.
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { device.openThread(selectedThreadId) }
            }
            .onChange(of: device.smsThreads) {
                selectPendingThread()
                showRequestedThread()
                // A text that arrives in the open conversation is read as it lands.
                markSelectedThreadRead()
            }
            .onChange(of: controlActiveState) { markSelectedThreadRead() }
            .onChange(of: device.requestedThreadId) { showRequestedThread() }
            .onChange(of: device.composeRequests) { startComposing() }
        }
    }

    /// The open conversation counts as read on this Mac while the window is
    /// in front, so its dot and the Dock's count clear, and stay clear after
    /// the phone reconnects or Pairfoil restarts. Not while it's behind
    /// another app's window or minimised: nobody is reading it. Nor when the
    /// page merely opened on it: nobody chose it yet.
    private func markSelectedThreadRead() {
        guard controlActiveState == .key, !state.isComposing, state.isSelectionChosen, let selectedThread,
              device.unreadCount(for: selectedThread) > 0 else { return }
        device.markThreadRead(selectedThread.id)
    }

    /// Selects the conversation asked for from outside, leaving a new
    /// message. Waits while the phone hasn't sent it yet.
    private func showRequestedThread() {
        guard let id = device.requestedThreadId, device.smsThreads.contains(where: { $0.id == id }) else { return }
        device.requestedThreadId = nil
        state.isComposing = false
        state.choose(id)
    }

    private func startComposing() {
        if state.selectedThreadId != Self.draftTag { state.threadBeforeComposing = state.selectedThreadId }
        state.pendingRecipient = nil
        state.isComposing = true
        state.choose(Self.draftTag)
    }

    private func cancelComposing() {
        state.isComposing = false
        if let previous = state.threadBeforeComposing {
            state.choose(previous)
        } else {
            state.showUnchosen(device.smsThreads.first?.id)
        }
    }

    /// Selects the conversation a new message started, once the phone reports it.
    private func selectPendingThread() {
        guard let pendingRecipient = state.pendingRecipient,
              let thread = device.smsThreads.first(where: { $0.addresses.count == 1 && ContactBook.isSameNumber($0.addresses[0], pendingRecipient) })
        else { return }
        state.choose(thread.id)
        state.pendingRecipient = nil
    }

    /// The list runs up into the toolbar's height, where its search pill
    /// sits level with the toolbar buttons. With the sidebar hidden those
    /// buttons are in that corner, so the list stays below them.
    private var searchTop: CGFloat { isSidebarCollapsed ? 0 : 8 }

    private var threadList: some View {
        // Selection is drawn here rather than by the list: a list's own is a
        // darker blue, and turns grey when the message field has focus.
        // Messages keeps the lighter accent colour on, always.
        List {
            // Room for the search pill, which the rows then scroll under.
            Color.clear
                .frame(height: searchTop + 40)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
                .accessibilityHidden(true)
            if state.isComposing {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.2), in: .circle)
                    Text("New Message")
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(.vertical, 4)
                .padding(.leading, 10)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 10))
                .listRowBackground(SelectionBackground(isSelected: true))
                .listRowSeparator(.hidden)
            }
            ForEach(filteredThreads) { thread in
                let isSelected = thread.id == state.selectedThreadId
                ThreadRow(thread: thread, device: device, isSelected: isSelected)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 10))
                    .listRowBackground(SelectionBackground(isSelected: isSelected))
                    .listRowSeparator(isSelected ? .hidden : .automatic)
                    .contentShape(.rect)
                    .onTapGesture { state.choose(thread.id) }
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .noTopScrollEdge()
        .modifier(FocusedOnAppear())
        .onMoveCommand { direction in
            let ids = filteredThreads.map(\.id)
            guard let current = state.selectedThreadId.flatMap(ids.firstIndex) else { return }
            switch direction {
            case .up where current > 0: state.choose(ids[current - 1])
            case .down where current < ids.count - 1: state.choose(ids[current + 1])
            default: break
            }
        }
        // Overlaid, not inset: the system draws the toolbar's band and its
        // line over any top inset, and the pill should have only rows
        // behind it, as in Messages.
        .overlay(alignment: .top) {
            SearchPill(text: Bindable(state).searchText)
                .padding(.horizontal, 10)
                .padding(.top, searchTop)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if device.contacts.isEmpty,
               device.smsThreads.contains(where: { $0.addresses.contains(where: ContactBook.isPhoneNumber) }) {
                // The phone only shares contacts once its Contacts Synchronizer
                // plugin is on and allowed to read them; until then every
                // conversation shows a bare number.
                Label {
                    Text("To see names, open KDE Connect on \(device.name), go to this Mac's plugin settings, and turn on Contacts Synchronizer.")
                } icon: {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .ignoresSafeArea(.container, edges: isSidebarCollapsed ? [] : .top)
    }
}

/// The list has focus when the page opens, so arrow keys move through it.
/// Its own focus state: the list is a separate SwiftUI hierarchy inside the
/// split view, which a focus state in the page can't reach.
private struct FocusedOnAppear: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onAppear { isFocused = true }
    }
}

/// The selected conversation's fill: the accent colour, inset and rounded.
private struct SelectionBackground: View {
    let isSelected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear))
            .padding(.horizontal, 8)
    }
}

private struct ThreadRow: View {
    let thread: SMSConversation
    let device: DeviceViewModel
    let isSelected: Bool

    /// Counting what was read on this Mac, not only on the phone.
    private var isUnread: Bool { device.unreadCount(for: thread) > 0 }

    private var secondary: AnyShapeStyle {
        isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        // Centred: with a three-line row the avatar and its dot sit in the
        // middle of it, as in Messages, not at the top.
        HStack(alignment: .center, spacing: 10) {
            // The list insets a row 8 pt inside the selection (measured in a
            // render); 10 more puts the avatar 18 pt in, as in Messages. The
            // dot is drawn in that margin and takes no room of its own.
            InitialsAvatar(name: device.title(for: thread), size: 36, photo: device.photo(for: thread),
                           isSenderID: device.isSenderID(thread))
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                        .frame(width: 8, height: 8)
                        .offset(x: -4)
                        .opacity(isUnread ? 1 : 0)
                        .accessibilityLabel("Unread")
                        .accessibilityHidden(!isUnread)
                }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(device.title(for: thread))
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(MessageDate.short(thread.lastDate))
                        .font(.caption)
                        .foregroundStyle(secondary)
                }
                Text(thread.snippet)
                    .font(.subheadline)
                    .foregroundStyle(secondary)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.vertical, 6)
    }
}

