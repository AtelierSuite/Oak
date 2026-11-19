#if os(iOS)
import SwiftUI
import UIKit

/// Registers the view it backs as a bar over a UIKit scroll view's edge, so that scroll view
/// draws its edge effect (the soft blur under Liquid Glass bars) behind it.
///
/// SwiftUI's `safeAreaBar` only drives the edge effect of SwiftUI scroll views; the web view's
/// scroll view is UIKit, so a custom bar over it has to opt in through
/// `UIScrollEdgeElementContainerInteraction` itself.
struct ScrollEdgeEffectAnchor: UIViewRepresentable {
    let scrollView: UIScrollView
    let edge: UIRectEdge

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        // The interaction shapes the effect around the container's subviews, not the
        // container itself, so it needs one element covering the bar's area.
        let element = UIView(frame: view.bounds)
        element.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        element.backgroundColor = .clear
        view.addSubview(element)
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.scrollView = scrollView
        interaction.edge = edge
        view.addInteraction(interaction)
        Self.useSoftStyle(on: scrollView, edge: edge)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard let interaction = view.interactions
            .compactMap({ $0 as? UIScrollEdgeElementContainerInteraction }).first else { return }
        if interaction.scrollView !== scrollView { interaction.scrollView = scrollView }
        if interaction.edge != edge { interaction.edge = edge }
        Self.useSoftStyle(on: scrollView, edge: edge)
    }

    /// The web view's scroll view resolves `.automatic` to no effect at all for a custom bar;
    /// ask for the soft blur system bars get.
    private static func useSoftStyle(on scrollView: UIScrollView, edge: UIRectEdge) {
        let effect = edge == .top ? scrollView.topEdgeEffect : scrollView.bottomEdgeEffect
        if effect.style != .soft { effect.style = .soft }
    }
}

extension View {
    /// Makes `scrollView` draw its edge effect behind this view, from this view's frame out to
    /// the screen edge.
    func scrollEdgeEffect(over scrollView: UIScrollView, edge: Edge) -> some View {
        background {
            ScrollEdgeEffectAnchor(scrollView: scrollView, edge: edge == .top ? .top : .bottom)
                .ignoresSafeArea(edges: edge == .top ? .top : .bottom)
        }
    }
}
#endif
