import SwiftUI

private struct TabHeaderBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

// UIRefreshControl normally draws above the first row. The tab heading occupies
// that space during a pull, so move the indicator down by the measured row height.
private struct RefreshControlOffset: UIViewRepresentable {
    final class Marker: UIView {
        private weak var control: UIRefreshControl?
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observation = nil
            var ancestor = superview
            while window != nil, let view = ancestor {
                if let scroll = view as? UIScrollView {
                    observation = scroll.observe(\.refreshControl, options: [.initial, .new]) { [weak self] scroll, _ in
                        MainActor.assumeIsolated { self?.attach(scroll.refreshControl) }
                    }
                    return
                }
                ancestor = view.superview
            }
            attach(nil)
        }

        private func attach(_ newControl: UIRefreshControl?) {
            if control !== newControl { control?.bounds.origin.y = 0 }
            control = newControl
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // UIKit manages the control's frame throughout the gesture. Offset its drawing space.
            control?.bounds.origin.y = -bounds.height
        }
    }

    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ uiView: Marker, context: Context) {}
}

struct TabHeader: View {
    let title: LocalizedStringResource
    let isSignedIn: Bool
    let openAccount: () -> Void

    fileprivate var profileButton: some View {
        Button(action: openAccount) {
            Image(systemName: isSignedIn ? "person.crop.circle.fill" : "person.crop.circle.badge.plus")
                .foregroundStyle(.blue)
                .frame(minWidth: UIDevice.current.userInterfaceIdiom == .phone ? 44 : nil,
                       minHeight: UIDevice.current.userInterfaceIdiom == .phone ? 44 : nil)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(isSignedIn ? Text("Libo/Libo Account") : Text("Sign in with Telegram"))
    }

    @ViewBuilder private var accountButton: some View {
        let button = profileButton.font(.title2).buttonStyle(.plain)
        if #available(iOS 26, *) {
            button.glassEffect(.regular.interactive(), in: Circle())
        } else {
            button.background(.regularMaterial, in: Circle())
        }
    }

    var row: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accountButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Reserve the same intrinsic size as the visible heading, including Dynamic Type.
            row
                .hidden()
                .background { RefreshControlOffset().allowsHitTesting(false) }
                .anchorPreference(key: TabHeaderBounds.self, value: .bounds) { $0 }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
        }
    }
}

struct TabRootHeader: ViewModifier {
    let header: TabHeader

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.navigationTitle(Text(verbatim: "")).navigationBarTitleDisplayMode(.inline)
                .floatingNavigationBar()
                .toolbar { ToolbarItem(placement: .topBarTrailing) { header.profileButton } }
        } else {
            content
                .overlayPreferenceValue(TabHeaderBounds.self) { bounds in
                    GeometryReader { viewport in
                        if let bounds {
                            let row = viewport[bounds]
                            header.row
                                .offset(y: min(0, row.minY))
                                .accessibilityHidden(row.maxY <= 0)
                                .allowsHitTesting(row.maxY > 0)
                        }
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
        }
    }
}
