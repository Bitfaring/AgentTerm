import AgentTermProtocol
import Foundation
import WidgetKit

/// Gives the widgets and the watch what the Mac says now, when it says
/// something else than they were last given.
@MainActor
final class WidgetFeed {
    /// What the widgets were last given.
    private var snapshot: WidgetSnapshot?
    /// The agents as the watch was last told of them.
    private var watchCards: (mac: String, cards: [AgentCard])?

    /// `again` also when it says the same, so that its time is the last one
    /// known. Without Pro they are given the Mac's name and nothing else.
    func give(_ now: WidgetSnapshot, sessions: [SessionInfo], isPro: Bool, again: Bool) {
        guard isPro else {
            watchCards = nil
            WatchLink.shared.tell(.failed(.needsPro))
            let locked = WidgetSnapshot.locked(macID: now.macID, mac: now.mac, at: now.at)
            if !locked.says(theSameAs: snapshot) { keep(locked) }
            return
        }
        let cards = AgentCard.cards(of: sessions)
        if watchCards?.mac != now.macID || watchCards?.cards != cards {
            watchCards = (now.macID, cards)
            WatchLink.shared.tell(.agents(WatchAgents(mac: now.mac, cards: cards, at: now.at)))
        }
        if again || !now.says(theSameAs: snapshot) { keep(now) }
    }

    /// A Mac was forgotten: what they show of it goes.
    func forget(mac: String) {
        guard (snapshot ?? WidgetStore.load())?.macID == mac else { return }
        watchCards = nil
        WatchLink.shared.tell(.failed(.notPaired))
        keep(nil)
    }

    private func keep(_ new: WidgetSnapshot?) {
        snapshot = new
        WidgetStore.save(new)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
