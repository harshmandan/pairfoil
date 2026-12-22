//
//  MessagesPane.swift
//  Pairfoil
//

import SwiftUI
import UniformTypeIdentifiers

/// The Messages page: the thread list and the open conversation. Each half
/// is its own view reading only what it shows. The split view hands both
/// halves to AppKit again whenever this body runs, so this body reads as
/// little as it can: whether there are threads, and the requests to open one.
struct MessagesPane: View {
    @Bindable var device: DeviceViewModel
    /// Opens on a new message, for design snapshots.
    var startsComposing = false
    /// True while the empty page is waiting on the phone's conversations.
    @State private var isSyncing = true
    @State private var syncAttempt = 0
    @Environment(\.isSidebarCollapsed) private var isSidebarCollapsed

    private var state: MessagesState { device.messages }

    var body: some View {
        if !device.hasThreads {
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
                ThreadListColumn(device: device)
            } trailing: {
                ConversationColumn(device: device)
            }
            // Each pane decides for itself how far up it reaches.
            .ignoresSafeArea(.container, edges: .top)
            .clearTitlebar()
            .toolbar {
                // In the toolbar itself, above the list: the toolbar takes
                // every click in its height, so a field drawn under it
                // couldn't be clicked.
                if !isSidebarCollapsed {
                    if #available(macOS 26.0, *) {
                        ToolbarItem(placement: .navigation) { ToolbarSearch(device: device) }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .navigation) { ToolbarSearch(device: device) }
                    }
                }
            }
            .onAppear {
                // No request for every conversation here: the phone was asked
                // when it connected, and sends new texts as they arrive.
                state.showRequestedThread(of: device)
                // Back where it was left; the newest conversation only on a
                // first visit, or once the one left open has gone.
                if !state.isComposing, !device.smsThreads.contains(where: { $0.id == state.selectedThreadId }) {
                    state.showUnchosen(device.smsThreads.first?.id)
                }
                if startsComposing { state.startComposing() }
                // Last, so a link that arrived while the page was closed wins.
                state.showLink(in: device)
            }
            .onChange(of: device.requestedThreadId) { state.showRequestedThread(of: device) }
            .onChange(of: device.composeRequests) { state.startComposing() }
            .onChange(of: state.link) { state.showLink(in: device) }
        }
    }
}

/// What the page does to its selection, shared by its two halves.
@MainActor
private extension MessagesState {
    /// Selects the conversation asked for from outside, leaving a new
    /// message. Waits while the phone hasn't sent it yet.
    func showRequestedThread(of device: DeviceViewModel) {
        guard let id = device.requestedThreadId, device.smsThreads.contains(where: { $0.id == id }) else { return }
        device.requestedThreadId = nil
        isComposing = false
        choose(id)
    }

    func startComposing() {
        if selectedThreadId != Self.draftTag { threadBeforeComposing = selectedThreadId }
        pendingRecipients = nil
        isComposing = true
        choose(Self.draftTag)
    }

    func cancelComposing(in device: DeviceViewModel) {
        isComposing = false
        if let previous = threadBeforeComposing {
            choose(previous)
        } else {
            showUnchosen(device.smsThreads.first?.id)
        }
    }

    /// Selects the conversation a new message started, once the phone reports it.
    func selectPendingThread(in device: DeviceViewModel) {
        guard let pendingRecipients,
              let thread = SMSConversation.thread(with: pendingRecipients, in: device.smsThreads)
        else { return }
        choose(thread.id)
        self.pendingRecipients = nil
    }
}

/// The open conversation, or a new message. It owns marking what's read,
/// since it's what's being read.
private struct ConversationColumn: View {
    let device: DeviceViewModel
    /// `.key` while this window is the key window of the active app: only
    /// then is the open conversation being read.
    @Environment(\.controlActiveState) private var controlActiveState

    private var state: MessagesState { device.messages }

    private var selectedThread: SMSConversation? {
        guard let selectedThreadId = state.selectedThreadId else { return nil }
        return device.smsThreads.first { $0.id == selectedThreadId }
    }

    var body: some View {
        Group {
            if state.isComposing && state.selectedThreadId == MessagesState.draftTag {
                NewConversationView(device: device, onSent: { numbers in
                    state.pendingRecipients = numbers
                    state.selectPendingThread(in: device)
                }, onCancel: { state.cancelComposing(in: device) })
                // A link to new people starts the new message over with them.
                .id(state.composeRevision)
            } else if let selectedThread {
                ConversationView(thread: selectedThread, device: device)
                    .id(selectedThread.id)
            } else {
                ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { markSelectedThreadRead() }
        .onChange(of: state.selectedThreadId) {
            guard let selectedThreadId = state.selectedThreadId, selectedThreadId != MessagesState.draftTag else { return }
            // Choosing a conversation leaves the new message.
            state.isComposing = false
            markSelectedThreadRead()
        }
        .task(id: state.selectedThreadId) {
            guard let selectedThreadId = state.selectedThreadId, selectedThreadId != MessagesState.draftTag else { return }
            // Waits for the selection to settle, so arrowing through the
            // list asks the phone only for the thread it stops on.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { device.openThread(selectedThreadId) }
        }
        .onChange(of: device.smsThreads) {
            state.selectPendingThread(in: device)
            state.showRequestedThread(of: device)
            // A text that arrives in the open conversation is read as it lands.
            markSelectedThreadRead()
        }
        .onChange(of: controlActiveState) { markSelectedThreadRead() }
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
}

/// The search field, and New Message beside it, where Messages has it.
private struct SearchRow: View {
    let device: DeviceViewModel

    var body: some View {
        HStack(spacing: 8) {
            SearchPill(text: Bindable(device.messages).searchText)
            Button { device.composeRequests += 1 } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .glassCircle()
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("n", modifiers: .command)
            .help("New Message")
            .accessibilityLabel("New Message")
        }
    }
}

/// The search row as a toolbar item, as wide as the list under it. Its own
/// view, so dragging the divider redraws only this.
private struct ToolbarSearch: View {
    let device: DeviceViewModel

    var body: some View {
        SearchRow(device: device)
            .frame(width: max(0, device.messages.listWidth - 20))
    }
}

/// Mail's row of filters: the chosen one is filled and named, the others
/// are symbols.
private struct FilterBar: View {
    @Binding var selection: ThreadFilter
    @Environment(\.reducesMotion) private var reducesMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ThreadFilter.allCases) { filter in
                let isSelected = filter == selection
                Button {
                    withAnimation(reducesMotion ? nil : .snappy(duration: 0.25)) { selection = filter }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: filter.systemImage)
                            .font(.system(size: 12, weight: .medium))
                        if isSelected {
                            Text(filter.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.secondary))
                    .frame(maxWidth: isSelected ? .infinity : 40)
                    .frame(height: 28)
                    .background {
                        if isSelected { Capsule().fill(Color.primary) }
                    }
                    .modifier(FilterGlass(isOn: !isSelected))
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(filter.title)
                .accessibilityLabel(filter.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }
}

private struct FilterGlass: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn { content.glassCapsule() } else { content }
    }
}

/// The thread list with its search. The search text lives here and in the
/// device's Messages state, so typing redraws only the list, not the
/// conversation beside it.
private struct ThreadListColumn: View {
    let device: DeviceViewModel
    @Environment(\.isSidebarCollapsed) private var isSidebarCollapsed
    /// The search the list is filtered by: the typed text, folded, once
    /// typing pauses. Nil until the first search is applied.
    @State private var appliedQuery: String?
    /// Rows have gone up under the search row and filters.
    @State private var isScrolled = false

    private var state: MessagesState { device.messages }

    private var filteredThreads: [ThreadSummary] {
        ThreadSummary.filter(device.threadSummaries, by: appliedQuery ?? "", showing: state.filter,
                             keeping: state.keptThreadId)
    }

    /// The list runs up under the toolbar, which holds the search row. With
    /// the sidebar hidden the toolbar's buttons are in that corner, so the
    /// list stays below them and has the search row itself.
    private static let toolbarHeight: CGFloat = 52
    private static let filterHeight: CGFloat = 28
    /// Under the filters, where the bar behind them ends and the rows start.
    private static let filterGap: CGFloat = 6
    private static let topId = "top"

    /// Room for what floats over the top of the list.
    private var topRoom: CGFloat {
        (isSidebarCollapsed ? 36 + 8 : Self.toolbarHeight) + Self.filterHeight + Self.filterGap
    }

    /// Flush left, where the selection fill sets its own inset, and clear
    /// of the scroller on the right.
    private static let threadRowInsets = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 10)

    var body: some View {
        // Selection is drawn here rather than by the list: a list's own is a
        // darker blue, and turns grey when the message field has focus.
        // Messages keeps the lighter accent colour on, always.
        ScrollViewReader { proxy in
        List {
            // Room for the search row and filters, which the rows then
            // scroll under.
            Color.clear
                .frame(height: topRoom)
                .id(Self.topId)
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
                        .accessibilityHidden(true)
                    Text("New Message")
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(.vertical, 4)
                .padding(.leading, 10)
                .listRowInsets(Self.threadRowInsets)
                .listRowBackground(SelectionBackground(isSelected: true))
                .listRowSeparator(.hidden)
            }
            ForEach(filteredThreads) { summary in
                let isSelected = summary.id == state.selectedThreadId
                ThreadRow(summary: summary, isSelected: isSelected)
                    .listRowInsets(Self.threadRowInsets)
                    .listRowBackground(SelectionBackground(isSelected: isSelected))
                    .listRowSeparator(isSelected ? .hidden : .automatic)
                    .contentShape(.rect)
                    .onTapGesture { state.choose(summary.id) }
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    // Pressing the row chooses it without relying on the tap
                    // gesture being turned into a press.
                    .accessibilityAction { state.choose(summary.id) }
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
        // behind it, as in Messages. Once rows are behind it, or the
        // pointer is over it, a blurred bar keeps them apart.
        .overlay(alignment: .top) {
            HoverBlurBar(isPinned: isScrolled) {
                VStack(spacing: 8) {
                    if isSidebarCollapsed { SearchRow(device: device) }
                    FilterBar(selection: Bindable(state).filter)
                }
                .padding(.horizontal, 10)
                .padding(.top, isSidebarCollapsed ? 0 : Self.toolbarHeight)
                .padding(.bottom, Self.filterGap)
            }
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, scrolled in
            isScrolled = scrolled
        }
        .overlay {
            if appliedQuery != nil, filteredThreads.isEmpty, !state.isComposing {
                Text(state.searchText.isBlank ? state.filter.emptyTitle : String(localized: "No Results"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }
        }
        // A filter's list starts at its top, however far down the last was.
        .onChange(of: state.filter) { proxy.scrollTo(Self.topId, anchor: .top) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { state.listWidth = $0 }
        .task(id: state.searchText) {
            let query = ThreadSummary.fold(state.searchText)
            // Clearing the search, or coming back to one, applies at once;
            // typing waits for a pause rather than filtering per keystroke.
            if query.isEmpty || appliedQuery == nil {
                appliedQuery = query
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { appliedQuery = query }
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
        RoundedRectangle(cornerRadius: Metrics.Radius.tile, style: .continuous)
            .fill(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear))
            .padding(.horizontal, 8)
    }
}

/// Equatable, and given only its summary: a row redraws when what it shows
/// changed, not whenever anything in the device did.
private struct ThreadRow: View, Equatable {
    let summary: ThreadSummary
    let isSelected: Bool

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
            InitialsAvatar(name: summary.title, size: 36, photo: summary.photo, isSenderID: summary.isSenderID)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    // Counting what was read on this Mac, not only on the phone.
                    Circle()
                        .fill(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                        .frame(width: 8, height: 8)
                        .offset(x: -4)
                        .opacity(summary.isUnread ? 1 : 0)
                }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(summary.title)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    if summary.isRCS { RCSTag() }
                    Spacer(minLength: 4)
                    // Turns from a time into "Yesterday" at midnight without
                    // waiting for something else to redraw the row.
                    RelativeTimeText(summary.date, daily: { date, now in MessageDate.short(date, now: now) })
                        .font(.caption)
                        .foregroundStyle(secondary)
                }
                Text(summary.snippet)
                    .font(.subheadline)
                    .foregroundStyle(secondary)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.vertical, 6)
        // One stop per conversation, not one for the dot, the name, the
        // time and the text.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.spokenLabel)
        .accessibilityValue(MessageDate.short(summary.date))
    }
}
