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
        // Navigation restoration can supply a query before the user opens search.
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

struct CatalogSearchField: View {
    @Binding var text: String
    let prompt: LocalizedStringResource
    var edge: LibrarySearchEdge? = nil
    var pinned = false
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            CatalogSearchBar(text: $text, prompt: prompt, edge: edge, pinned: pinned, focusOnAppearance: text.isEmpty)
            Button(action: close) {
                let icon = Label("Close search", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                if #available(iOS 26, *) {
                    icon.glassEffect(.regular.interactive(), in: Capsule())
                } else {
                    icon.background(.regularMaterial, in: Capsule())
                }
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum CatalogScrollAnchor { case top }

struct CatalogSearchPanel<Query: Equatable>: ViewModifier {
    @Binding var text: String
    let query: Query
    let prompt: LocalizedStringResource
    var firstEpisodeID: String? = nil
    var startsWithEpisodes = false
    @Binding var search: CatalogSearchSession

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if search.isPresented {
                    CatalogSearchField(text: $text, prompt: prompt) { search.close(text: &text) }
                        .padding(.leading, 8)
                        .padding(.trailing, 16)
                }
                content.scrollDismissesKeyboard(.interactively)
            }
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
                    if startsWithEpisodes, let firstEpisodeID {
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

private struct CatalogSearchBar: UIViewRepresentable {
    @Binding var text: String
    let prompt: LocalizedStringResource
    let edge: LibrarySearchEdge?
    var pinned = false
    var focusOnAppearance = false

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

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = SearchBar()
        bar.focusOnAppearance = focusOnAppearance
        bar.text = text
        bar.searchBarStyle = .minimal
        bar.enablesReturnKeyAutomatically = false
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        edge?.attach(bar, pinned: pinned)
        context.coordinator.text = $text
        bar.placeholder = AppLocalization.string(prompt)
        if !bar.searchTextField.isFirstResponder, bar.text != text { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
    }
}
