import AgentTermProtocol
import AgentTermTelemetry
import StoreKit

/// Whether this Apple Account has AgentTerm Pro, and buying it. StoreKit is
/// the one that knows, offline too; the last answer is kept for the moment
/// before it has said, as when iOS launches the app for Siri or the watch.
@MainActor
final class ProStore: ObservableObject {
    static let shared = ProStore()

    @Published private(set) var isPro: Bool
    /// The paywall, while it is shown.
    @Published var isOffered = false
    @Published private(set) var products: [ProPlan.Offer: Product] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var buying: ProPlan.Offer?
    /// What to tell about the last thing tried.
    @Published var said: String?
    /// Whether what it has renews, so that there is something to manage.
    @Published private(set) var isSubscribed = false

    private static let key = "pro.owned"

    private init() {
        #if DEBUG
        // The tests of what Pro adds do not buy it first: said once, and
        // kept for when iOS launches the app by itself.
        if let given = ProcessInfo.processInfo.environment["AGENTTERM_PRO"] { UserDefaults.standard.set(given == "1", forKey: Self.givenKey) }
        #endif
        isPro = UserDefaults.standard.bool(forKey: Self.key) || Self.isGiven
        // For as long as the app runs, as this store is.
        Task {
            await refresh()
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await refresh()
            }
        }
    }

    #if DEBUG
    private static let givenKey = "pro.given"
    private static var isGiven: Bool { UserDefaults.standard.bool(forKey: givenKey) }
    #else
    private static let isGiven = false
    #endif

    /// Asks StoreKit what this account has. One that ran out or was paid
    /// back is not among it.
    func refresh() async {
        var owned: Set<String> = []
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let transaction) = entitlement { owned.insert(transaction.productID) }
        }
        let offers = ProPlan.Offer.allCases.filter { owned.contains($0.productID) }
        isSubscribed = offers.contains { $0 != .lifetime }
        UserDefaults.standard.set(!offers.isEmpty, forKey: Self.key)
        let now = !offers.isEmpty || Self.isGiven
        if now != isPro { isPro = now }
    }

    func offer(from place: TelemetryEvent.ProPlace) {
        guard !isPro else { return }
        Telemetry.shared.record(.proOffered(from: place))
        said = nil
        isOffered = true
    }

    func load() async {
        guard products.isEmpty, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let found = (try? await Product.products(for: ProPlan.Offer.allCases.map(\.productID))) ?? []
        products = Dictionary(uniqueKeysWithValues: ProPlan.Offer.allCases.compactMap { offer in found.first { $0.id == offer.productID }.map { (offer, $0) } })
        said = products.isEmpty ? ProPlan.noStore : nil
    }

    func buy(_ offer: ProPlan.Offer) async {
        guard buying == nil, let product = products[offer] else { return }
        buying = offer
        defer { buying = nil }
        said = nil
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let transaction) = result { await transaction.finish() }
                await refresh()
            case .pending: said = ProPlan.waiting
            case .userCancelled: break
            @unknown default: break
            }
        } catch {
            said = error.localizedDescription
        }
    }

    func restore() async {
        said = nil
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            said = error.localizedDescription
            return
        }
        await refresh()
        if !isPro { said = ProPlan.nothingToRestore }
    }
}
