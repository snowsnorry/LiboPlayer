import SwiftUI

private struct CategoryStyle {
    var symbol: String
    let top: Color
    let bottom: Color

    init(_ symbol: String, _ top: Int, _ bottom: Int) {
        func color(_ rgb: Int) -> Color {
            Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
        }
        self.symbol = symbol
        self.top = color(top)
        self.bottom = color(bottom)
    }

    static let all = CategoryStyle("square.grid.2x2.fill", 0xBB40FF, 0x950BE3)

    // Studio tag IDs keep the artwork and ordering stable across editorial renames.
    static let ordered: [(id: String, style: CategoryStyle)] = [
        ("NAzFYaVnXIKgk2J339aQ", .init("building.columns.fill", 0xFFA527, 0xEB7000)),
        ("5inPJkiGKeeuQN0ZNPrw", .init("person.3.fill", 0x3887FF, 0x004DEE)),
        ("Lb6JTy3gjDs1UinPkHnd", .init("atom", 0x19D1CB, 0x00A39A)),
        ("Q2OYaGjrrxnldKSytbZn", .init("magnifyingglass", 0x5449FF, 0x271BB6)),
        ("j95Q5cBJQTtrQLH9Nz56", .init("brain.head.profile", 0xFD4EAF, 0xDE0B7D)),
        ("DilmLCggiFxHcFENChPg", .init("briefcase.fill", 0x32D077, 0x00993C)),
        ("AUA2XEN7VtA9jxgIWcLo", .init("cpu", 0x25B0FF, 0x0088E8)),
        ("YrhA7gKAg3gNvSbhIYNv", .init("teddybear.fill", 0xFF7872, 0xE94437)),
        ("jFKQOtfaiHBDiYAWJ3ZP", .init("theatermasks.fill", 0xFF5161, 0xE31A19))
    ]

    static func style(for id: String) -> CategoryStyle {
        if let match = ordered.first(where: { $0.id == id }) { return match.style }
        let index = id.utf8.reduce(0) { ($0 * 31 + Int($1)) % ordered.count }
        var fallback = ordered[index].style
        fallback.symbol = "tag.fill"
        return fallback
    }
}

private struct CategoryGrid: Layout {
    let singleColumn: Bool
    let isPad: Bool
    private let spacing: CGFloat = 9

    private func columns(for width: CGFloat) -> Int {
        if singleColumn { return 1 }
        if isPad { return max(1, Int((width + spacing) / (185 + spacing))) }
        return 2
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let proposedWidth = proposal.width ?? .infinity
        let width = proposedWidth.isFinite ? proposedWidth : subviews[0].sizeThatFits(.unspecified).width
        let count = columns(for: width)
        let cellWidth = max(0, (width + spacing) / CGFloat(count) - spacing)
        let cellProposal = ProposedViewSize(width: cellWidth, height: nil)
        let height = subviews.map { $0.sizeThatFits(cellProposal).height }.max() ?? 0
        let rows = (subviews.count + count - 1) / count
        return CGSize(width: width, height: CGFloat(rows) * (height + spacing) - spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let count = columns(for: bounds.width)
        let rows = (subviews.count + count - 1) / count
        let dx = (bounds.width + spacing) / CGFloat(count)
        let dy = (bounds.height + spacing) / CGFloat(rows)
        let cell = ProposedViewSize(width: max(0, dx - spacing), height: max(0, dy - spacing))
        for (index, subview) in subviews.enumerated() {
            let origin = CGPoint(x: bounds.minX + CGFloat(index % count) * dx,
                                 y: bounds.minY + CGFloat(index / count) * dy)
            subview.place(at: origin, anchor: .topLeading, proposal: cell)
        }
    }
}

struct SearchCategories: View {
    let categories: [StudioCategory]
    let navigate: (LibraryRoute) -> Void
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .headline) private var fontSize: CGFloat = 18

    private var ordered: [StudioCategory] {
        let ids = CategoryStyle.ordered.map(\.id)
        return categories.sorted { (ids.firstIndex(of: $0.id) ?? ids.count) < (ids.firstIndex(of: $1.id) ?? ids.count) }
    }

    var body: some View {
        CategoryGrid(singleColumn: typeSize.isAccessibilitySize, isPad: UIDevice.current.userInterfaceIdiom == .pad) {
            card(AppLocalization.string("All Shows"), style: .all, route: .homeSection(.allShows))
            ForEach(ordered) { category in
                card(category.name, style: .style(for: category.id), route: .category(category))
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 16)
        .padding(.bottom, 20)
    }

    private func card(_ title: String, style: CategoryStyle, route: LibraryRoute) -> some View {
        let compact = UIDevice.current.userInterfaceIdiom == .phone && player.hasPlayer
        return Button { navigate(route) } label: {
            ZStack(alignment: .bottomLeading) {
                Color.clear.aspectRatio(compact ? 1.87 : 1.72, contentMode: .fit)
                ViewThatFits(in: .horizontal) {
                    Text(title).fixedSize()
                    Text(title)
                        .frame(maxWidth: fontSize * 8, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(.white)
                .padding(12)
                .padding(.top, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .background {
                LinearGradient(colors: [style.top, style.bottom], startPoint: .top, endPoint: .bottom)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: style.symbol)
                            .resizable().scaledToFit()
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(.black.opacity(0.43))
                            .frame(width: 80, height: compact ? 56 : 64)
                            .padding(.top, 9)
                            .padding(.trailing, 10)
                            .accessibilityHidden(true)
                    }
                    .overlay(.black.opacity(contrast == .increased ? 0.26 : 0))
            }
            .clipShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct CategoryShowsScreen: View {
    @Environment(PodcastLibrary.self) private var library
    let category: StudioCategory
    let openShow: (Show) -> Void
    @State private var members: Set<String>?
    @State private var errorMessage: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let members {
                let shows = library.shows.filter { members.contains($0.id) }
                if shows.isEmpty {
                    ContentUnavailableView("No Shows in This Category", systemImage: "square.grid.2x2")
                } else {
                    ScrollView { ShowGrid(shows: shows, openShow: openShow) }
                }
            } else if let errorMessage {
                ContentUnavailableView { Text(errorMessage) } actions: {
                    Button("Try Again") { retry += 1 }
                }
            } else {
                ProgressView("Loading shows…")
            }
        }
        .listScreenTitle(Text(category.name))
        .task(id: Load(session: ObjectIdentifier(library.session), retry: retry)) {
            members = nil
            errorMessage = nil
            do {
                let source = try await library.sessionForRequest()
                let result = try await source.categoryShows(category)
                guard !Task.isCancelled, source === library.session else { return }
                members = result
            } catch {
                if !Task.isCancelled { errorMessage = LibraryError.message(for: error) }
            }
        }
    }

    private struct Load: Equatable {
        let session: ObjectIdentifier
        let retry: Int
    }
}
