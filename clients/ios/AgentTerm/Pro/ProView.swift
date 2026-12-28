import AgentTermProtocol
import StoreKit
import SwiftUI

/// What AgentTerm Pro adds, and its prices.
struct ProView: View {
    @ObservedObject var store: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen = ProPlan.Offer.yearly

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(ProPlan.name).font(.largeTitle.bold())
                    VStack(alignment: .leading, spacing: 16) { ForEach(ProPlan.features) { FeatureRow(feature: $0) } }
                    Text(ProPlan.stillFree).font(.footnote).foregroundStyle(.secondary)
                    offers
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not Now") { dismiss() }.accessibilityIdentifier("pro-close") } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await store.load() }
        .onChange(of: store.isPro) { _, isPro in if isPro { dismiss() } }
    }

    @ViewBuilder
    private var offers: some View {
        if store.products.isEmpty {
            if store.isLoading { ProgressView().frame(maxWidth: .infinity) } else { Button("Try Again") { Task { await store.load() } } }
        } else {
            VStack(spacing: 10) {
                ForEach(ProPlan.Offer.allCases, id: \.self) { offer in
                    if let product = store.products[offer] { OfferRow(offer: offer, price: product.displayPrice, isChosen: chosen == offer) { chosen = offer } }
                }
            }
        }
    }

    @ViewBuilder
    private var buyButton: some View {
        if let product = store.products[chosen] {
            Button {
                Task { await store.buy(chosen) }
            } label: {
                Group {
                    if store.buying != nil { ProgressView() } else { Text("Get Pro for \(product.displayPrice) \(chosen.period)") }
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
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").foregroundStyle(isChosen ? Palette.tint : .secondary)
                Text(offer.title).font(.headline)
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

/// Pro in Settings: what it is, or that it is on.
struct ProSection: View {
    @ObservedObject var store = ProStore.shared
    @State private var managing = false

    var body: some View {
        Section {
            if store.isPro {
                Label("\(ProPlan.name) is on", systemImage: "checkmark.seal.fill").accessibilityIdentifier("pro-on")
                if store.isSubscribed { Button("Manage Subscription") { managing = true } }
            } else {
                Button {
                    store.offer(from: .settings)
                } label: {
                    Label("Get \(ProPlan.name)", systemImage: "sparkles")
                }
                .accessibilityIdentifier("pro-get")
            }
        } footer: {
            if !store.isPro { Text(ProPlan.features.map(\.title).joined(separator: ", ") + ".") }
        }
        .manageSubscriptionsSheet(isPresented: $managing)
    }
}
