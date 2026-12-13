import SwiftUI

struct PadLibraryLinks: View {
    let openSection: (LibrarySection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { collectionLinks }.fixedSize(horizontal: true, vertical: false)
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 0) {
                    GridRow { link(.following); link(.saved) }
                    GridRow { link(.downloaded); link(.history) }
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) { collectionLinks }
            }
            Divider()
        }
        .padding(.horizontal, 24)
    }

    @ViewBuilder private var collectionLinks: some View {
        ForEach(LibrarySection.allCases, id: \.self) { section in link(section) }
    }

    private func link(_ section: LibrarySection) -> some View {
        Button { openSection(section) } label: {
            HStack(spacing: 6) {
                Image(systemName: section.icon)
                LibrarySectionLabel(section: section)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .font(.headline)
            .foregroundStyle(.blue)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
    }
}
