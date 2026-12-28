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
    /// Which plan it has, and what becomes of it.
    @Published private(set) var holding = ProPlan.Holding()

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
        // A renewal changed or cancelled is no transaction.
        Task { for await _ in Product.SubscriptionInfo.Status.updates { await refresh() } }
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
        var found = ProPlan.Holding()
        for await entitlement in Transaction.currentEntitlements {
            guard case .verified(let transaction) = entitlement, let offer = ProPlan.Offer(productID: transaction.productID) else { continue }
            if offer == .lifetime {
                found.hasLifetime = true
            } else {
                found.subscription = offer
                found.until = transaction.expirationDate
                found.renewal = await Self.renewal(of: transaction)
            }
        }
        if found != holding { holding = found }
        UserDefaults.standard.set(found.current != nil, forKey: Self.key)
        let now = found.current != nil || Self.isGiven
        if now != isPro { isPro = now }
    }

    private static func renewal(of transaction: Transaction) async -> ProPlan.Renewal {
        guard let group = transaction.subscriptionGroupID, let statuses = try? await Product.SubscriptionInfo.status(for: group) else { return .unknown }
        for status in statuses {
            guard case .verified(let info) = status.renewalInfo, info.currentProductID == transaction.productID else { continue }
            guard info.willAutoRenew else { return .stops }
            return info.autoRenewPreference.flatMap(ProPlan.Offer.init(productID:)).map(ProPlan.Renewal.goesOn) ?? .unknown
        }
        return .unknown
    }

    /// The button over the sessions: the offer, or the plan it has and the
    /// others it can change to.
    func open() {
        guard isPro else { return offer(from: .header) }
        said = nil
        isOffered = true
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
