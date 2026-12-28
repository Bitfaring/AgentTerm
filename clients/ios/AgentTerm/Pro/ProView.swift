import AgentTermProtocol
import StoreKit
import SwiftUI

/// What AgentTerm Pro adds, and its prices; once it is bought, the plan it
/// is bought as, and the others to change to.
struct ProView: View {
    @ObservedObject var store: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: ProPlan.Offer
    @State private var managing = false

    init(store: ProStore) {
        self.store = store
        _chosen = State(initialValue: store.holding.current ?? .yearly)
    }

    private var holding: ProPlan.Holding { store.holding }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(ProPlan.name).font(.largeTitle.bold())
                    if store.isPro {
                        plan
                        offers
                        features
                    } else {
                        features
                        offers
                    }
                    if let said = store.said { Text(said).font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("pro-said") }
                    Text(ProPlan.renewal).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        Button("Restore Purchases") { Task { await store.restore() } }.accessibilityIdentifier("pro-restore")
                        Link("Terms", destination: ProPlan.terms)
                        Link("Privacy", destination: ProPlan.privacy)
                    }
                    .font(.footnote)
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.canvas.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { buyButton }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(store.isPro ? "Done" : "Not Now") { dismiss() }.accessibilityIdentifier("pro-close") } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await store.load() }
        .onChange(of: store.isPro) { _, isPro in if isPro { dismiss() } }
        .onChange(of: holding.current) { _, current in if let current { chosen = current } }
        .manageSubscriptionsSheet(isPresented: $managing)
        .onChange(of: managing) { _, isOpen in if !isOpen { Task { await store.refresh() } } }
    }

    @ViewBuilder
    private var features: some View {
        VStack(alignment: .leading, spacing: 16) { ForEach(ProPlan.features) { FeatureRow(feature: $0) } }
        Text(ProPlan.stillFree).font(.footnote).foregroundStyle(.secondary)
    }

    /// The plan it has, in words.
    private var plan: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(holding.status { $0.formatted(date: .abbreviated, time: .omitted) } ?? "\(ProPlan.name) is on.", systemImage: "checkmark.seal.fill")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pro-status")
            if holding.subscription != nil { Button(ProPlan.manage) { managing = true }.accessibilityIdentifier("pro-manage") }
        }
    }

    /// With Lifetime there is nothing left to change to.
    private var shown: [ProPlan.Offer] { holding.hasLifetime ? [.lifetime] : ProPlan.Offer.allCases }

    @ViewBuilder
    private var offers: some View {
        if store.products.isEmpty {
            if store.isLoading { ProgressView().frame(maxWidth: .infinity) } else { Button("Try Again") { Task { await store.load() } } }
        } else {
            VStack(spacing: 10) {
                ForEach(shown, id: \.self) { offer in
                    if let product = store.products[offer] {
                        OfferRow(offer: offer, price: product.displayPrice, isChosen: chosen == offer, isCurrent: holding.current == offer) { chosen = offer }
                    }
                }
                if chosen == .lifetime, !holding.hasLifetime, holding.paysTwiceWithLifetime {
                    Text(ProPlan.lifetimeKeepsSubscription).font(.footnote).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("pro-lifetime-note")
                }
            }
        }
    }

    @ViewBuilder
    private var buyButton: some View {
        if let product = store.products[chosen], holding.canBuy(chosen) {
            Button {
                Task { await store.buy(chosen) }
            } label: {
                Group {
                    if store.buying != nil { ProgressView() } else { Text("\(holding.current == nil ? "Get Pro" : "Change to \(chosen.title)") for \(product.displayPrice) \(chosen.period)") }
                }
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.buying != nil)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(.bar)
            .accessibilityIdentifier("pro-buy")
        }
    }
}

private struct FeatureRow: View {
    let feature: ProPlan.Feature

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: feature.symbol).font(.title3).foregroundStyle(Palette.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.headline)
                Text(feature.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct OfferRow: View {
    let offer: ProPlan.Offer
    let price: String
    let isChosen: Bool
    let isCurrent: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").foregroundStyle(isChosen ? Palette.tint : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(offer.title).font(.headline)
                    if isCurrent { Text(ProPlan.yours).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(price).font(.headline)
                Text(offer.period).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(isChosen ? Palette.tint : Palette.hairline, lineWidth: isChosen ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pro-\(offer.rawValue)")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
