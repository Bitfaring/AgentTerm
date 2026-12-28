import Combine
import Foundation

/// Says that something of the model changed, once for all that changed in
/// one turn of the run loop, when the new values are in place: what is made
/// with AppKit is brought up to date then.
@MainActor
final class ModelObserver {
    private var tokens: Set<AnyCancellable> = []
    private var isWaiting = false
    private let changed: () -> Void

    init(_ changes: [ObservableObjectPublisher], changed: @escaping () -> Void) {
        self.changed = changed
        for change in changes {
            change.sink { [weak self] _ in MainActor.assumeIsolated { self?.changeComes() } }.store(in: &tokens)
        }
    }

    /// A change is told of before it is made.
    private func changeComes() {
        guard !isWaiting else { return }
        isWaiting = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isWaiting = false
            self.changed()
        }
    }
}
