import SwiftUI
import UIKit

struct CatalogSearchSession {
    private(set) var isPresented = false
    private var changed = false
    var returnToTop = false

    mutating func open() {
        changed = false
        isPresented = true
    }

    mutating func update(text: String, changed queryChanged: Bool) {
        if !text.isEmpty { isPresented = true }
        if isPresented && queryChanged { changed = true }
    }

    mutating func close(text: inout String) {
        returnToTop = changed || !text.isEmpty
        text = ""
        isPresented = false
        changed = false
    }
}

struct CatalogSearchButton: View {
    let prompt: LocalizedStringResource
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label { Text(prompt) } icon: { Image(systemName: "magnifyingglass") }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
    }
}

struct SearchBarBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct CatalogSearchPresentation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPresented: Bool

    static let animation = Animation.easeInOut(duration: 0.22)
    static var transition: AnyTransition { .opacity.combined(with: .offset(y: -8)) }

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : Self.animation, value: isPresented)
    }
}

extension View {
    // A single field outside recycled list headers keeps its keyboard and selection.
    func anchoredSearchField<Field: View>(isPresented: Bool, onHeightChange: @escaping (CGFloat) -> Void,
                                          @ViewBuilder field: @escaping () -> Field) -> some View {
        overlayPreferenceValue(SearchBarBounds.self) { anchor in
            GeometryReader { geometry in
                if let anchor {
                    let bounds = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        if isPresented {
                            field()
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
                                .transition(CatalogSearchPresentation.transition)
                        }
                    }
                    .modifier(CatalogSearchPresentation(isPresented: isPresented))
                    .frame(width: bounds.width)
                    .offset(x: bounds.minX, y: bounds.minY)
                }
            }
        }
    }
}

struct CatalogSearchField: View {
    @Binding var text: String
    let prompt: LocalizedStringResource
    var edge: LibrarySearchEdge? = nil
    var pinned = false
    var isActive: Binding<Bool> = .constant(true)
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            CatalogSearchBar(text: $text, prompt: prompt, edge: edge, pinned: pinned, isActive: isActive)
            if isActive.wrappedValue { closeButton }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var closeButton: some View {
        Button(action: close) {
            let icon = Label("Close search", systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            if #available(iOS 26, *) {
                icon.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                icon.background(.regularMaterial, in: Capsule())
            }
        }
        .buttonStyle(.plain)
    }
}

enum CatalogScrollAnchor { case top }

struct CatalogSearchPanel<Query: Equatable>: ViewModifier {
    @Binding var text: String
    let query: Query
    let prompt: LocalizedStringResource
    var firstEpisodeID: String? = nil
    var isEpisodeCollection = false
    @Binding var search: CatalogSearchSession

    @ViewBuilder private var searchField: some View {
        if search.isPresented {
            CatalogSearchField(text: $text, prompt: prompt) { search.close(text: &text) }
                .padding(.leading, 8)
                .padding(.trailing, 16)
                .transition(CatalogSearchPresentation.transition)
        }
    }

    func body(content: Content) -> some View {
        let list = content.scrollDismissesKeyboard(.interactively)
        ScrollViewReader { proxy in
            Group {
                if isEpisodeCollection && UIDevice.current.userInterfaceIdiom == .pad {
                    // Keep the list scrolling underneath both the title and the search field.
                    if #available(iOS 26, *) {
                        list.safeAreaBar(edge: .top, spacing: 0) { searchField }
                    } else {
                        list.safeAreaInset(edge: .top, spacing: 0) { searchField }
                    }
                } else {
                    VStack(spacing: 0) {
                        searchField
                        list
                    }
                }
            }
            .modifier(CatalogSearchPresentation(isPresented: search.isPresented))
            .onChange(of: query, initial: true) { old, new in
                search.update(text: text, changed: old != new)
            }
            .onChange(of: text) {
                guard search.isPresented else { return }
                if let firstEpisodeID {
                    proxy.scrollTo(firstEpisodeID, anchor: .top)
                } else {
                    proxy.scrollTo(CatalogScrollAnchor.top, anchor: .top)
                }
            }
            .onChange(of: search.returnToTop && text.isEmpty) { _, ready in
                if ready {
                    if isEpisodeCollection, let firstEpisodeID {
                        proxy.scrollTo(firstEpisodeID, anchor: .top)
                    } else {
                        proxy.scrollTo(CatalogScrollAnchor.top, anchor: .top)
                    }
                    search.returnToTop = false
                }
            }
        }
    }
}

struct CatalogSearchBar: UIViewRepresentable {
    @Binding var text: String
    let prompt: LocalizedStringResource
    let edge: LibrarySearchEdge?
    var pinned = false
    @Binding var isActive: Bool

    final class SearchBar: UISearchBar {
        var focusOnAppearance = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil && focusOnAppearance {
                focusOnAppearance = false
                becomeFirstResponder()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, isActive: $isActive) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = SearchBar()
        bar.focusOnAppearance = isActive && text.isEmpty
        bar.text = text
        bar.searchBarStyle = .minimal
        bar.enablesReturnKeyAutomatically = false
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        edge?.attach(bar, pinned: pinned)
        context.coordinator.text = $text
        context.coordinator.isActive = $isActive
        bar.placeholder = AppLocalization.string(prompt)
        if !isActive && bar.searchTextField.isFirstResponder { bar.resignFirstResponder() }
        if !bar.searchTextField.isFirstResponder, bar.text != text { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var text: Binding<String>
        var isActive: Binding<Bool>

        init(text: Binding<String>, isActive: Binding<Bool>) {
            self.text = text
            self.isActive = isActive
        }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
            if !isActive.wrappedValue { isActive.wrappedValue = true }
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
    }
}
