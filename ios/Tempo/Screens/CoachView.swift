import SwiftUI

/// One coach conversation: the transcript, the confirm cards, and what the coach is carrying
/// into it from before (#87).
///
/// Pushed from `CoachHomeView`, which owns the list of conversations and the New chat button.
/// The setup interview presents this screen directly with `onboarding: true` and no thread —
/// see `threadID`.
struct CoachView: View {
    var onboarding = false
    /// The conversation this transcript is (#87). Nil only during the setup interview, which
    /// has no thread list to come from: `ChatStore.load` then resolves the live thread (or
    /// starts one) so the interview is still recorded as a conversation like any other.
    var threadID: UUID? = nil

    @EnvironmentObject private var store: RunStore
    @EnvironmentObject private var router: TabRouter
    @Environment(\.dismiss) private var dismiss
    @StateObject private var chat = ChatStore()
    @ObservedObject private var consent = CoachConsentStore.shared
    /// This thread's own row, for the title and the day its predecessor ended. Nil until the
    /// read answers, and on the interview path, where there is no list to show a title on.
    @State private var thread: CoachThreads.Row?
    @State private var draft = ""
    /// The composer's focus, so a tap on the transcript can put the keyboard away (#186).
    /// Sending leaves it alone: the athlete may be mid-thought.
    @FocusState private var composerFocused: Bool

    /// iMessage-style drag-from-the-right to reveal per-message timestamps.
    @GestureState private var timeReveal: CGFloat = 0

    /// Context-aware suggestions: inferred from today's session state, this week's
    /// misses, the projection, and how long it's been since the last conversation.
    private var quickReplies: [String] {
        guard store.plan != nil else {
            return ["Assess me and propose a goal", "How's my week looking?", "Analyze my last run"]
        }
        var suggestions: [String] = []

        // Stale conversation → lead with the general check-in.
        let lastTalked = chat.messages.last?.timestamp ?? .distantPast
        if Date.now.timeIntervalSince(lastTalked) > 3 * 86_400 {
            suggestions.append("How's my week looking?")
        }

        if let session = store.todaySession {
            if session.status == "done" {
                suggestions.append("Break down today's run")
                suggestions.append("What's the focus tomorrow?")
            } else if (session.isQuality || session.type == "long"), store.checkInForToday == nil {
                suggestions.append("What's today's session for?")
                suggestions.append("Something feels off today")
            } else {
                suggestions.append("What's today's session for?")
            }
        } else {
            suggestions.append("How should I use this rest day?")
        }

        let today = PlanDates.todayString
        if store.sessions.contains(where: { $0.status == "planned" && $0.date < today && $0.type != "rest" }) {
            suggestions.append("I missed a session. What now?")
        }

        if let projected = store.plan?.projected_finish_s,
           let goal = store.goal?.goalTimeSeconds, projected > goal {
            suggestions.append("How do we close the gap?")
        } else {
            suggestions.append("Am I on track?")
        }

        var seen = Set<String>()
        return suggestions.filter { seen.insert($0).inserted }.prefix(3).map { $0 }
    }

    /// Breathing room between the newest message and the composer, so the end of the
    /// conversation reads as the end.
    static let gapAboveComposer: CGFloat = 20
    private static let bottomID = "coach.bottom"

    var body: some View {
        VStack(spacing: 0) {
            // Pinned, not the first row of the transcript. The transcript opens scrolled to its
            // newest message, so in anything longer than a screen the only Back button started
            // out of sight, on a pushed screen with no tab bar: the way out of a conversation
            // was to know it was up there and scroll for it (David, 2026-11-04).
            header
                .padding(.horizontal, 20)
                .padding(.top, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 18) {
                            if let note = pickingUpNote { pickingUpCard(note) }
                            ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, msg in
                                if index == 0 || !Calendar.current.isDate(msg.timestamp, inSameDayAs: chat.messages[index - 1].timestamp) {
                                    daySeparator(msg.timestamp)
                                }
                                messageRow(msg)
                                    .id(msg.id)
                            }
                            if chat.isThinking { thinking.id("thinking") }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, Self.gapAboveComposer)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Scroll target *below* the bottom padding. Scrolling to the last message
                        // pinned that bubble's own bottom edge to the viewport and left the padding
                        // off-screen, so the newest reply sat flush on the composer and read as if
                        // more might be hidden beneath it (David, 2026-10-14).
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                }
                .defaultScrollAnchor(.bottom)
                .scrollIndicators(.hidden)
                // Dragging the conversation down pulls the keyboard down with the finger, and a
                // tap on it puts the keyboard away. Before #186 neither did, so the only way out
                // of the keyboard was to leave the tab.
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture { composerFocused = false }
                // The keyboard (or a composer growing a line) shortens the transcript from the
                // bottom, and a shorter viewport keeps its top edge: the newest message slid
                // under the composer. Only while typing, so a shrink on arrival from "See in
                // chat" can't yank the athlete off the message they were sent to.
                .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { old, new in
                    guard composerFocused, new < old else { return }
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 20)
                        .updating($timeReveal) { value, state, _ in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            state = max(min(value.translation.width, 0), -64)
                        }
                )
                .animation(.spring(duration: 0.3), value: timeReveal)
                .onChange(of: chat.messages) { _, msgs in
                    // Arriving from What changed → "See in chat": land on that message, not
                    // the bottom.
                    if scrollToFocus(proxy) { return }
                    if !msgs.isEmpty {
                        withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    }
                }
                // The tab was already alive under the pushed ledger, so no reload will fire.
                .onChange(of: router.coachFocus) { _, _ in _ = scrollToFocus(proxy) }
                .onChange(of: chat.isThinking) { _, thinking in
                    if thinking { withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
                }
            }
            if let error = chat.errorText {
                Text(error)
                    .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.danger)
                    .padding(.horizontal, 20).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Not in `danger`: nothing has gone wrong, and red is what a failure looks like.
            if let notice = chat.usageNotice {
                Text(notice)
                    .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.textSecondary)
                    .padding(.horizontal, 20).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if consent.maySend {
                if !chat.isThinking && !chat.messages.isEmpty && !onboarding {
                    quickReplyRow
                }
                inputBar
            } else {
                // The transcript stays readable: it lives in Supabase, and reading it sends
                // nothing to anyone. It is the next message that needs the athlete's OK.
                Card { CoachConsentNotice() }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
        }
        .background(Tokens.Palette.canvas)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear(perform: takeDraft)
        .onChange(of: router.coachDraft?.id) { _, _ in takeDraft() }
        .task {
            chat.onboardingMode = onboarding
            chat.runStore = store
            // Before `load`: it scopes every read and write to this thread, and resolves one
            // itself only when nothing handed it one.
            chat.threadID = threadID
            await chat.load(context: store.coachContext(onboarding: onboarding))
            if let id = chat.threadID {
                thread = (try? await CoachThreadService.threads())?.first { $0.id == id }
            }
        }
        // An intake sent while this tab was already alive — `load` has run, so hand it over
        // here. `sendIntake` ignores one that has already gone.
        .onChange(of: store.intakeHandoff?.id) { _, _ in
            Task { await chat.sendIntake(runStore: store) }
        }
        .onChange(of: consent.maySend) { _, maySend in
            guard maySend else { return }
            Task { await chat.consentGranted(context: store.coachContext(onboarding: onboarding)) }
        }
    }

    /// Move a draft handed over by the router into the composer, unsent, and clear it so
    /// coming back here later does not refill the box ("Change race or date", #233).
    ///
    /// An athlete's own half-typed message wins: nothing is overwritten. And never during the
    /// setup interview, which asks its own questions and has no screen to have come from.
    private func takeDraft() {
        guard !onboarding, let handed = router.coachDraft else { return }
        router.coachDraft = nil
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = handed.text }
    }

    /// Scroll to the message What changed asked for, if it is in the loaded history. Left
    /// pending while it isn't: on a fresh Coach tab the history hasn't arrived yet. A message
    /// older than what the chat loads simply never matches, and the view opens at the bottom.
    private func scrollToFocus(_ proxy: ScrollViewProxy) -> Bool {
        guard let focus = router.coachFocus,
              chat.messages.contains(where: { $0.id == focus }) else { return false }
        router.coachFocus = nil
        proxy.scrollTo(focus, anchor: .center)
        return true
    }

    private var header: some View {
        HStack(spacing: 12) {
            // The interview is presented, not pushed, so it has nothing to go back to.
            if !onboarding {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Tokens.Palette.textPrimary)
                        .frame(width: 40, height: 40)
                        .background(Tokens.Palette.surface, in: Circle())
                }
                .buttonStyle(Pressable())
                .accessibilityLabel("Back to your conversations")
            } else {
                Circle().fill(Tokens.Well.accent.insetFill).frame(width: 44, height: 44)
                    .overlay(Text("C").font(Tokens.Font.display(18)).foregroundStyle(Tokens.Palette.accentText))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Tokens.Font.display(22)).foregroundStyle(Tokens.Palette.textPrimary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }

    /// The thread's own title once it has one. A live conversation has not been written up
    /// yet, so it is "Coach" rather than a topic the app would be guessing at.
    private var title: String {
        guard !onboarding, let thread, let written = thread.title, !written.isEmpty else { return "Coach" }
        return written
    }

    private var subtitle: String {
        if onboarding { return "Setup interview · a few questions" }
        let said = chat.messages.count
        guard said > 0 else { return "Calm expert · sees your real runs" }
        return said == 1 ? "1 message in this conversation" : "\(said) messages in this conversation"
    }

    /// What the coach is carrying into this conversation — the previous one's recap and how
    /// many durable facts it holds (#87, mockup screen 2).
    ///
    /// The same two values that go to the model in `CoachContext.memory`, deliberately: a
    /// note that said something else would be a second, prettier summary of a context nobody
    /// could check. Absent on a first-ever conversation, and during the interview, where
    /// there is nothing behind it to pick up from.
    private var pickingUpNote: String? {
        guard !onboarding else { return nil }
        return CoachThreads.pickingUpNote(
            previousSummary: chat.carried.previousSummary,
            previousDayLabel: chat.carried.previousEndedAt.map {
                $0.formatted(.dateTime.weekday(.abbreviated))
            },
            memoryCount: chat.carried.facts.count
        )
    }

    private func pickingUpCard(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Picking up from", color: Tokens.Palette.info)
            Text(note)
                .font(Tokens.Font.ui(14))
                .foregroundStyle(Tokens.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Bubble + optional action card, sliding left on drag to reveal the timestamp.
    private func messageRow(_ msg: ChatMessage) -> some View {
        let progress = Double(min(-timeReveal / 64, 1))
        return ZStack(alignment: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                bubble(text: msg.text, isUser: msg.role == .user)
                if let action = msg.action {
                    actionCard(for: msg.id, action: action, state: msg.actionState)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: timeReveal)

            Text(msg.timestamp, format: .dateTime.hour().minute())
                .font(Tokens.Font.mono(10))
                .foregroundStyle(Tokens.Palette.textTertiary)
                .fixedSize()
                .opacity(progress)
                .offset(x: 44 * (1 - progress))
                .allowsHitTesting(false)
        }
    }

    private func daySeparator(_ date: Date) -> some View {
        Text(dayLabel(date))
            .font(Tokens.Font.mono(10)).tracking(1.2)
            .foregroundStyle(Tokens.Palette.textTertiary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
    }

    private func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "TODAY" }
        if Calendar.current.isDateInYesterday(date) { return "YESTERDAY" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased()
    }

    private func bubble(text: String, isUser: Bool) -> some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            Text(.init(text))   // renders markdown emphasis if the coach uses it
                .font(Tokens.Font.ui(15))
                .lineSpacing(3)
                .foregroundStyle(isUser ? Tokens.Palette.onVolt : Tokens.Palette.textPrimary)
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
                .background(isUser ? Tokens.Palette.volt : Tokens.Palette.elevated)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            if !isUser { Spacer(minLength: 40) }
        }
    }

    /// The run an amend card would change, as loaded on the phone.
    private func recorded(for action: ProposedAction) -> RunCorrection.Recorded? {
        guard let id = action.run_id.flatMap(UUID.init(uuidString:)),
              let run = store.runs.first(where: { $0.id == id }) else { return nil }
        return RunCorrection.Recorded(distance_m: run.distanceM, duration_s: run.durationS, avg_hr: run.avgHR)
    }

    @ViewBuilder
    private func runPreview(_ preview: RunCorrection.CardPreview) -> some View {
        switch preview {
        case .computed(let rows, let notes):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(rows, id: \.label) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.label.uppercased())
                            .font(Tokens.Font.mono(10)).tracking(1)
                            .foregroundStyle(Tokens.Palette.textTertiary)
                            .frame(width: 64, alignment: .leading)
                        if let before = row.before {
                            Text(before + "  →")
                                .font(Tokens.Font.mono(13))
                                .foregroundStyle(Tokens.Palette.textSecondary)
                        }
                        Text(row.after)
                            .font(Tokens.Font.mono(13))
                            .foregroundStyle(Tokens.Palette.textPrimary)
                    }
                }
                ForEach(notes, id: \.self) { note in
                    Text(note).font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.textSecondary)
                }
            }
        case .rejected(let message):
            Text(message).font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.danger)
        case .runNotLoaded:
            Text("This run isn't loaded on the phone, so there's nothing to preview. Confirm works it out from the saved run.")
                .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.textSecondary)
        }
    }

    /// The race a create_plan card will save, read from the request Confirm sends rather than
    /// from the coach's summary (#184). On 15 Oct the summary said "5K" and the payload named
    /// no distance; the goal was saved as a marathon, and nothing on screen disagreed.
    @ViewBuilder
    private func planGoalLine(for action: ProposedAction, state: ChatMessage.ActionState) -> some View {
        if let request = chat.planRequest(for: action, runStore: store) {
            let line = request.cardLine(calendar: RunStore.cal)
            if !line.isEmpty {
                Text(line)
                    .font(Tokens.Font.ui(13, .semibold))
                    .foregroundStyle(state == .dismissed ? Tokens.Palette.textTertiary : Tokens.Palette.textSecondary)
            }
            // What the summary can't be trusted to say: the target and the week it builds, from
            // the same request Confirm sends. A change said in chat that didn't reach the card
            // shows up here, before the tap.
            Text([request.targetLine, action.intake?.settingsLine].compactMap { $0 }.joined(separator: " · "))
                .font(Tokens.Font.ui(13))
                .foregroundStyle(state == .dismissed ? Tokens.Palette.textTertiary : Tokens.Palette.textSecondary)
            if request.distanceLabel == nil, state == .pending || state == .failed {
                Text("No race distance on this card. Ask the coach to name it before you confirm.")
                    .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.danger)
            }
        }
    }

    /// Confirm card for a coach-proposed change. Walks pending → applying → applied/failed,
    /// and stays on screen after resolving as evidence the change actually landed.
    ///
    /// A card the conversation has moved past stays too, greyed like a dismissed one, so the
    /// transcript still reads as what happened. It has no buttons: see `OpenProposal`.
    private func actionCard(for messageID: UUID, action: ProposedAction, state cardState: ChatMessage.ActionState) -> some View {
        var closed: OpenProposal.Reason?
        if case .closed(let reason) = chat.proposalStatus(messageID) { closed = reason }
        let state = closed == nil ? cardState : .dismissed
        // A failure the card earned on its own stated facts. Confirm resends that payload
        // unchanged, so it would reach the identical throw: what this card needs is the
        // coach, not another tap (#317).
        let rejected = state == .failed && chat.rejectedCards.contains(messageID)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(actionTitle(action.type), color: borderColor(for: state))
            Text(action.displaySummary)
                .font(Tokens.Font.ui(14, .medium))
                .foregroundStyle(state == .dismissed ? Tokens.Palette.textTertiary : Tokens.Palette.textPrimary)
            if action.type == "create_plan" {
                planGoalLine(for: action, state: state)
            }
            // What Confirm will close, said by code (#238). Only while it is still an offer:
            // once applied there is no goal left to name, and the summary is the record.
            if action.type == GoalRetirement.actionType,
               [ChatMessage.ActionState.pending, .failed, .applying].contains(state) {
                Text(GoalRetirement.cardLine(goal: store.goal, plan: store.plan))
                    .font(Tokens.Font.ui(13, .semibold))
                    .foregroundStyle(store.goal == nil && store.plan == nil
                                     ? Tokens.Palette.danger : Tokens.Palette.textSecondary)
            }

            // A run card's numbers, worked out by code from the run as stored (#206): what
            // Confirm will write, shown before the tap. Only while the card is still an offer;
            // once applied, the loaded run already carries the change.
            if [ChatMessage.ActionState.pending, .failed, .applying].contains(state),
               let preview = RunCorrection.cardPreview(for: action, run: recorded(for: action), units: store.units) {
                runPreview(preview)
            }

            if let closed {
                Text(closed.line)
                    .font(Tokens.Font.ui(13)).foregroundStyle(Tokens.Palette.textTertiary)
            } else {
            switch state {
            case .pending, .failed:
                if chat.confirmQueue.isAwaitingTurn(messageID) {
                    // Tapped, but a confirm ahead of it is still applying. Leaving the buttons
                    // up would be a lie twice over: the tap is already banked, and tapping
                    // again does nothing (#38).
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(Tokens.Palette.textTertiary)
                        Text("Queued. One change at a time…")
                            .font(Tokens.Font.ui(13)).foregroundStyle(Tokens.Palette.textTertiary)
                    }
                } else {
                    if state == .failed {
                        Text(rejected
                             ? "This card can't be applied as it stands. Tell the coach what to change, and confirm the card it sends back."
                             : "That didn't go through. Confirm to retry.")
                            .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.danger)
                    }
                    HStack(spacing: 8) {
                        // No Retry on a rejected card: the only button left is the one that
                        // clears it, and the line above says what to do instead (#317).
                        if !rejected {
                            Button {
                                Task { _ = await chat.confirm(messageID, runStore: store) }
                            } label: {
                                Text(state == .failed ? "Retry" : "Confirm")
                                    .font(Tokens.Font.ui(14, .bold))
                                    .foregroundStyle(Tokens.Palette.onVolt)
                                    .padding(.horizontal, 18).padding(.vertical, 9)
                                    .background(Tokens.Palette.volt)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(Pressable())
                        }
                        Button {
                            Task { await chat.dismiss(messageID, runStore: store) }
                        } label: {
                            Text("Dismiss")
                                .font(Tokens.Font.ui(14, .medium))
                                .foregroundStyle(Tokens.Palette.textSecondary)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(Tokens.Palette.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().strokeBorder(Tokens.Palette.elevated, lineWidth: 1))
                        }
                        .buttonStyle(Pressable())
                    }
                }
            case .applying:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(Tokens.Palette.accentText)
                    Text(chat.busyLabel ?? "Applying…")
                        .font(Tokens.Font.ui(13)).foregroundStyle(Tokens.Palette.textSecondary)
                }
            case .applied:
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Tokens.Palette.success)
                    Text("Applied").font(Tokens.Font.ui(13, .semibold)).foregroundStyle(Tokens.Palette.success)
                }
            case .dismissed:
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle").foregroundStyle(Tokens.Palette.textTertiary)
                    Text("Dismissed").font(Tokens.Font.ui(13)).foregroundStyle(Tokens.Palette.textTertiary)
                }
            }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(borderColor(for: state).opacity(0.4), lineWidth: 1)
        )
        .padding(.trailing, 40)
        .animation(.easeInOut(duration: 0.2), value: state)
    }

    private func borderColor(for state: ChatMessage.ActionState) -> Color {
        switch state {
        case .applied: return Tokens.Palette.success
        case .failed: return Tokens.Palette.danger
        case .dismissed: return Tokens.Palette.textTertiary
        default: return Tokens.Palette.accentText
        }
    }

    private func actionTitle(_ type: String) -> String {
        switch type {
        case "amend_run": return "Edit run"
        case "add_run": return "Log run"
        case "set_risk_tolerance": return "Training mode"
        case "remember": return "Remember this"
        case GoalRetirement.actionType: return "End goal"
        default: return "Proposed change"
        }
    }

    private var thinking: some View {
        HStack(spacing: 10) {
            TypingDots()
            Text(chat.busyLabel ?? "Coach is thinking…")
                .font(Tokens.Font.ui(12)).foregroundStyle(Tokens.Palette.textTertiary)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Tokens.Palette.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .transition(.opacity)
    }

    private var quickReplyRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(quickReplies, id: \.self) { reply in
                    Button {
                        Task { await chat.send(reply, context: store.coachContext(onboarding: onboarding)) }
                    } label: {
                        Text(reply)
                            .font(Tokens.Font.ui(13, .medium))
                            .foregroundStyle(Tokens.Palette.textSecondary)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Tokens.Palette.surface)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(Tokens.Palette.elevated, lineWidth: 1))
                    }
                    .buttonStyle(Pressable())
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 2)
        .padding(.bottom, 10)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Message your coach…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .font(Tokens.Font.ui(15))
                .foregroundStyle(Tokens.Palette.textPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Tokens.Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Tokens.Palette.elevated, lineWidth: 1))
                .focused($composerFocused)
                .onSubmit(sendDraft)
            Button(action: sendDraft) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Tokens.Palette.onVolt)
                    .frame(width: 44, height: 44)
                    .background(chat.isThinking ? Tokens.Palette.elevated : Tokens.Palette.volt)
                    .clipShape(Circle())
            }
            .buttonStyle(Pressable())
            .disabled(chat.isThinking)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Tokens.Palette.inset)
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        Task { await chat.send(text, context: store.coachContext(onboarding: onboarding)) }
    }
}

/// Staggered pulse — unmistakably "alive" while the coach works.
struct TypingDots: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Tokens.Palette.voltMark)
                    .frame(width: 7, height: 7)
                    .scaleEffect(animating ? 1.0 : 0.55)
                    .opacity(animating ? 1.0 : 0.35)
                    .animation(
                        .easeInOut(duration: 0.45)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i) * 0.15),
                        value: animating
                    )
            }
        }
        .onAppear { animating = true }
    }
}

#Preview {
    CoachView(threadID: UUID())
        .environmentObject(RunStore())
        .environmentObject(TabRouter())
        .preferredColorScheme(.dark)
}
