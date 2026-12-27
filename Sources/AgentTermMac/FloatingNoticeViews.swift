import AgentTermProtocol
import SwiftUI

/// The agents' notices, floating over the middle of the window at its top,
/// in the centre (#225, decided by the owner on 2026-11-22): drawn over the
/// content, they take no room from it, so the terminal under them keeps its
/// size when one shows and when it goes. The newest is on top. Only the
/// cards take the pointer: what is around them is the terminal's.
struct FloatingNoticeStack: View {
    @ObservedObject var notices: NoticeStack

    /// As wide as a notice gets, so that a long answer does not span the
    /// window; less in a narrow middle.
    static let width: CGFloat = 560

    var body: some View {
        let shown = notices.floating.shown
        Group {
            if !shown.isEmpty {
                // Scrolled only when the stack is taller than the middle:
                // a scroll view takes the pointer over all of its room.
                ViewThatFits(in: .vertical) {
                    cards(shown)
                    ScrollView { cards(shown) }.scrollIndicators(.hidden)
                }
                .frame(maxWidth: Self.width)
                .padding(.horizontal, 12)
                // No identifier of its own: with one card in it, SwiftUI
                // gives the stack's identifier to that card, which then is
                // not found by its own (#225). Each card is named.
                .accessibilityElement(children: .contain)
            }
        }
        .animation(.easeOut(duration: 0.2), value: shown.map(\.id))
    }

    private func cards(_ shown: [FloatingNotices.Shown]) -> some View {
        VStack(spacing: 8) {
            ForEach(shown) { one in
                FloatingNoticeCard(id: one.id, notice: one.notice, goes: one.goes, stays: notices.floating.stays)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 14)
    }
}

/// An agent finished its task or waits for the user (#22): which session,
/// and why. Touching it opens it.
///
/// What the agent said shows on up to six lines, the end of it, where an
/// agent comes to the point; when that leaves something out, Show All
/// opens the notice out to the whole of it, to be scrolled when it is long
/// (#62). The session's name gives way in the middle, so that why it is
/// told is never the part cut off.
private struct FloatingNoticeCard: View {
    @EnvironmentObject private var model: AppModel
    /// The host's number for the notice.
    let id: UInt64
    let notice: AgentNotice
    /// When it goes by itself: nil while it stays, its agent waiting or the
    /// pointer over it.
    let goes: Date?
    /// How long one that goes by itself is on show.
    let stays: TimeInterval
    @State private var openedOut = false

    /// The lines shown before the notice is opened out.
    static let lines = 6

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: AgentStateMark.symbol(for: notice.state)).foregroundStyle(AgentStateMark.color(for: notice.state))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(notice.name) \(notice.why)")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("\(notice.name) \(notice.why)")
                if openedOut, let full = notice.full {
                    ScrollView {
                        Text(full)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxHeight: 220)
                    .accessibilityIdentifier("agent-notice-all")
                } else if let detail = notice.detail {
                    Text((notice.detailIsCut ? "…" : "") + detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(Self.lines)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if notice.detailIsCut {
                Button(openedOut ? "Show Less" : "Show All") { openedOut.toggle() }
                    .controlSize(.small)
                    .help(openedOut ? "Show the end of what the agent said" : "Show all of what the agent said")
                    .accessibilityIdentifier("agent-notice-more")
            }
            if let goes {
                // How long it has left, counted down (the owner's ask, 2026-11-22).
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let left = FloatingNotices.secondsLeft(until: goes, at: timeline.date)
                    Text(FloatingNotices.countdown(left))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                        .help(FloatingNotices.goesIn(left))
                        .accessibilityLabel(FloatingNotices.goesIn(left))
                        .accessibilityIdentifier("floating-notice-countdown-\(notice.session)")
                }
            }
            Button("Open") { model.open(notice) }
                .controlSize(.small)
                .accessibilityIdentifier("floating-notice-open-\(notice.session)")
            Button("Dismiss") { model.dismissFloatingNotice(id) }
                .controlSize(.small)
                .accessibilityIdentifier("floating-notice-dismiss-\(notice.session)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        // Not see-through: it is read over a terminal's text.
        .background(AgentStateMark.color(for: notice.state).opacity(0.14), in: shape)
        .background(Theme.panel, in: shape)
        .overlay(shape.strokeBorder(AgentStateMark.color(for: notice.state).opacity(0.45), lineWidth: 1))
        .overlay(alignment: .bottomLeading) {
            // The same time left, as a line that runs out along its foot.
            if let goes {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    GeometryReader { room in
                        let part = max(0, min(1, goes.timeIntervalSince(timeline.date) / max(stays, 1)))
                        Capsule()
                            .fill(AgentStateMark.color(for: notice.state).opacity(0.7))
                            .frame(width: room.size.width * part, height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        .contentShape(shape)
        .onTapGesture { model.open(notice) }
        // It does not go while the pointer is over it (#225).
        .onHover { model.notices.hover(notice: id, $0) }
        .onDisappear { model.notices.hover(notice: id, false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floating-notice-\(notice.session)")
        // Another notice of the session starts as short as the first did.
        .onChange(of: notice) { _, _ in openedOut = false }
    }
}
