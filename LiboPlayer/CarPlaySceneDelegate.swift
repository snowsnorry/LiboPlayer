import CarPlay
import Observation

@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPSessionConfigurationDelegate {
    private enum Shelf {
        case home(HomeSection), latest, saved, downloaded, show(Show)

        var source: QueueSource {
            switch self {
            case .home(let section): .homeSection(section)
            case .latest: .latestEpisodes
            case .saved: .saved
            case .downloaded: .downloaded
            case .show(let show): .show(show.id)
            }
        }

        @MainActor func title(in library: PodcastLibrary) -> String {
            switch self {
            case .home(let section): section.title(in: library.home)
            case .latest: AppLocalization.string("Latest Episodes")
            case .saved: AppLocalization.string(LibrarySection.saved.title)
            case .downloaded: AppLocalization.string(LibrarySection.downloaded.title)
            case .show(let show): show.name
            }
        }
    }

    @Observable fileprivate final class Page {
        var index = 0
    }

    @MainActor @Observable fileprivate final class PlayedFilter {
        var hidesPlayed = true

        func row(detail: String?) -> CPListItem {
            let item = CPListItem(text: AppLocalization.string("Hide Played Episodes"), detailText: detail,
                                  image: UIImage(systemName: hidesPlayed ? "checkmark.square" : "square"),
                                  accessoryImage: nil, accessoryType: .none)
            item.handler = { _, done in self.hidesPlayed.toggle(); done() }
            return item
        }
    }

    @Observable fileprivate final class LoadState {
        var error: String?
    }

    @MainActor @Observable fileprivate final class HomeLimits {
        var sections = CPListTemplate.maximumSectionCount
        var items = CPListTemplate.maximumItemCount

        func refresh() {
            sections = CPListTemplate.maximumSectionCount
            items = CPListTemplate.maximumItemCount
        }
    }

    private let playback = PlaybackEnvironment.shared
    private var library: PodcastLibrary { playback.library }
    private var player: PodcastPlayer { playback.player }
    private let artwork = CarPlayArtwork()
    private var controller: CPInterfaceController?
    private var configuration: CPSessionConfiguration?
    private let homeLimits = HomeLimits()
    private var refresh: Task<Void, Never>?
    private var archive: Task<Void, Never>?
    private let loadState = LoadState()

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        controller = interfaceController
        configuration = CPSessionConfiguration(delegate: self)
        homeLimits.refresh()
        interfaceController.setRootTemplate(rootTemplate(), animated: false, completion: nil)
        refresh = Task {
            if !library.ready { await library.refresh(quietIfCached: true) }
            guard !Task.isCancelled else { return }
            observeCatalog()
        }
    }

    private func rootTemplate() -> CPTabBarTemplate {
        let home = list(title: AppLocalization.string("Home")) { owner, list in owner.updateHome(list) }
        home.tabTitle = home.title
        home.tabImage = UIImage(systemName: "house")
        let media = libraryTemplate()
        media.tabTitle = media.title
        media.tabImage = UIImage(systemName: "square.stack")
        return CPTabBarTemplate(templates: [home, media])
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        controller = nil
        configuration = nil
        refresh?.cancel()
        archive?.cancel()
    }

    private func observeCatalog() {
        guard controller != nil else { return }
        withObservationTracking {
            _ = library.session
            _ = library.subscriptions
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeCatalog() }
        }
        loadArchive()
    }

    private func loadArchive() {
        archive?.cancel()
        loadState.error = nil
        archive = Task {
            player.useAccount()
            async let home: Void = library.loadHomeItems(history: player.history)
            do { try await library.loadArchive() }
            catch { if !Task.isCancelled { loadState.error = LibraryError.message(for: error) } }
            if !Task.isCancelled { await player.prepareRestoredContinuation() }
            await home
        }
    }

    private func list(title: String?, render: @escaping (CarPlaySceneDelegate, CPListTemplate) -> Void) -> CPListTemplate {
        let list = CPListTemplate(title: title, sections: [])
        observe(list, render: render)
        return list
    }

    private func observe(_ list: CPListTemplate, render: @escaping (CarPlaySceneDelegate, CPListTemplate) -> Void) {
        guard controller != nil else { return }
        withObservationTracking {
            render(self, list)
        } onChange: { [weak self, weak list] in
            Task { @MainActor in
                if let list { self?.observe(list, render: render) }
            }
        }
    }

    private func push(_ template: CPTemplate) {
        guard let controller, controller.topTemplate !== template else { return }
        controller.pushTemplate(template, animated: true, completion: nil)
    }

    private func episodes(in shelf: Shelf) -> [Episode] {
        let rows: [Episode]
        switch shelf {
        case .home(let section): rows = library.homeEpisodes(for: section, player: player)
        case .latest: return latestEpisodes()
        case .saved: rows = library.savedEpisodes
        case .downloaded: rows = library.collection.downloaded
        case .show(let show): rows = library.episodes[show.id] ?? []
        }
        return rows.filter { !$0.locked && !library.unavailableIDs.contains($0.id) }
    }

    func sessionConfiguration(_ sessionConfiguration: CPSessionConfiguration, limitedUserInterfacesChanged limitedUserInterfaces: CPLimitableUserInterface) {
        homeLimits.refresh()
    }

    private func updateHome(_ list: CPListTemplate) {
        list.emptyViewTitleVariants = [AppLocalization.string(library.busy ? "Loading shows…" : "No Results")]
        list.updateSections(homeSections(maxSections: homeLimits.sections, maxItems: homeLimits.items))
    }

    private func homeSections(maxSections: Int, maxItems: Int) -> [CPListSection] {
        guard maxSections > 0, maxItems > 0 else { return [] }
        let listening = Shelf.home(.listening)
        let resume = Array(episodes(in: listening).prefix(4))
        let selections = library.home.selections.map { HomeSection.selection($0.id) }
        let order: [HomeSection] = selections + [.editors, .investigations, .weekly, .top, .allShows]
        let destinations = order.filter(hasHomeContent)
        let required = destinations.filter { $0 == .weekly || $0 == .allShows }
        let resumeBudget = max(0, maxItems - required.count)
        var listeningSection: CPListSection?
        if !resume.isEmpty, resumeBudget > 0 {
            if #available(iOS 26, *) {
                let preview = Array(resume.prefix(min(4, CPMaximumNumberOfGridImages)))
                let tiles = preview.map { episode in
                    HomeTile(title: episode.name, address: cover(for: episode),
                             status: CarPlayEpisodeStatus(episode: episode, player: player)) { [weak self] in
                        self?.play(episode.id, from: listening)
                    }
                }
                let row = homeTileRow(tiles, title: listening.title(in: library))
                row.handler = { [weak self] _, done in self?.openShelf(listening); done() }
                listeningSection = CPListSection(items: [row])
            } else {
                listeningSection = shelfSection(listening, preview: Array(resume.prefix(resumeBudget)))
            }
        }

        let usedItems = listeningSection?.items.count ?? 0
        let availableRows = maxItems - usedItems
        let sectionBudget = max(required.count, maxSections - (usedItems > 0 ? 1 : 0))
        let capacity = min(sectionBudget, availableRows)
        let optional = destinations.filter { !required.contains($0) }
        let chosen = Set((required + optional).prefix(capacity))
        var navigation = destinations.filter(chosen.contains).map { section in
            row(section.title(in: library.home), image: section == .allShows ? symbol("square.grid.2x2") : nil) { [weak self] in
                self?.openHome(section)
            }
        }
        if navigation.count < availableRows, let retry = catalogRetryRow() { navigation.append(retry) }
        guard let listeningSection else { return navigation.isEmpty ? [] : [CPListSection(items: navigation)] }
        guard !navigation.isEmpty else { return [listeningSection] }
        if maxSections == 1 {
            let items = listeningSection.items + navigation
            if let header = listeningSection.header {
                return [CPListSection(items: items, header: header, headerSubtitle: nil, headerImage: nil,
                                      headerButton: listeningSection.headerButton, sectionIndexTitle: nil)]
            }
            return [CPListSection(items: items)]
        }
        // CPListTemplate owns the visual boundary between these two native sections.
        return [listeningSection, CPListSection(items: navigation)]
    }

    private struct HomeTile {
        let title: String
        let address: String?
        let status: CarPlayEpisodeStatus
        let select: () -> Void
    }

    private func hasHomeContent(_ section: HomeSection) -> Bool {
        switch section {
        case .allShows: !library.shows.isEmpty
        case .top: !library.topShows.isEmpty
        case .investigations: !library.home.investigations.isEmpty
        default: !episodes(in: .home(section)).isEmpty
        }
    }

    @available(iOS 26, *)
    private func homeTileRow(_ tiles: [HomeTile], title: String? = nil) -> CPListImageRowItem {
        // Condensed elements put the thumbnail beside the title in a horizontal button.
        func element(_ tile: HomeTile, image: UIImage) -> CPListImageRowItemCondensedElement {
            CPListImageRowItemCondensedElement(image: tile.status.cover(image, showProgress: true),
                                               imageShape: .roundedRectangle, title: tile.title,
                                               subtitle: tile.status.subtitle(), accessorySymbolName: nil)
        }
        let elements = tiles.map { tile in
            element(tile, image: artwork.cached(tile.address) ?? artwork.placeholder)
        }
        let row = CPListImageRowItem(text: title, condensedElements: elements, allowsMultipleLines: true)
        for (index, tile) in tiles.enumerated() where tile.address != nil && artwork.cached(tile.address) == nil {
            artwork.load(tile.address) { [weak row] image in
                guard let row else { return }
                var updated = row.elements
                updated[index] = element(tile, image: image)
                row.elements = updated
            }
        }
        row.listImageRowHandler = { _, index, done in
            if tiles.indices.contains(index) { tiles[index].select() }
            done()
        }
        return row
    }

    private func catalogRetryRow() -> CPListItem? {
        guard !library.ready, !library.busy, let error = library.message else { return nil }
        return row(AppLocalization.string("Retry Loading Episodes"), detail: error) { [weak self] in
            guard let self else { return }
            Task { await self.library.refresh(quietIfCached: true) }
        }
    }

    private func openHome(_ section: HomeSection) {
        switch section {
        case .allShows:
            let page = Page()
            push(list(title: section.title(in: library.home)) { owner, list in
                owner.updateShowCatalog(list, page: page)
            })
        case .top, .investigations:
            let page = Page()
            push(list(title: section.title(in: library.home)) { owner, list in
                var items: [CPListItem]
                if section == .investigations {
                    items = owner.paged(owner.library.home.investigations, page: page) { season in
                        owner.catalogRow(season.title, artwork: season.artwork) { [weak owner] in
                            owner?.openShelf(.home(.investigation(season.id)))
                        }
                    }
                } else {
                    items = owner.paged(owner.library.topShows, page: page, item: owner.showRow)
                }
                if let retry = owner.catalogRetryRow() { items.append(retry) }
                list.emptyViewTitleVariants = [AppLocalization.string(owner.library.busy ? "Loading shows…" : "No Results")]
                list.updateSections([CPListSection(items: items)])
            })
        default: openShelf(.home(section))
        }
    }

    private func updateShowCatalog(_ list: CPListTemplate, page: Page) {
        let shows = library.shows
        let retry = catalogRetryRow()
        let count = shows.count + (retry == nil ? 0 : 1)
        let limit = homeLimits.items
        list.emptyViewTitleVariants = [AppLocalization.string(library.busy ? "Loading shows…" : "No Results")]
        guard limit > 0 else {
            list.leadingNavigationBarButtons = []
            list.trailingNavigationBarButtons = []
            list.updateSections([])
            return
        }

        let last = max(0, count - 1) / limit
        let index = min(page.index, last)
        let start = index * limit
        var items = shows.dropFirst(start).prefix(limit).map(showRow)
        if index == last, let retry { items.append(retry) }
        list.leadingNavigationBarButtons = index > 0 ? [
            CPBarButton(title: AppLocalization.string("Previous Page")) { _ in page.index = index - 1 }
        ] : []
        list.trailingNavigationBarButtons = index < last ? [
            CPBarButton(title: AppLocalization.string("Next Page")) { _ in page.index = index + 1 }
        ] : []
        list.updateSections([CPListSection(items: items)])
    }

    private func catalogRow(_ title: String, artwork address: String?, action: @escaping () -> Void) -> CPListItem {
        let item = row(title, image: artwork.cached(address) ?? artwork.placeholder, action: action)
        artwork.load(address) { [weak item] in item?.setImage($0) }
        return item
    }

    private func showRow(_ show: Show) -> CPListItem {
        catalogRow(show.name, artwork: show.artwork) { [weak self] in self?.openShelf(.show(show)) }
    }

    private func latestEpisodes(limit: Int = .max) -> [Episode] {
        let unavailable = library.unavailableIDs
        return Array(library.feed.lazy.filter { !$0.locked && !unavailable.contains($0.id) }.prefix(limit))
    }

    private struct PreviewItem: Equatable {
        let episode: Episode
        let status: CarPlayEpisodeStatus
        let artwork: String?
        let playing: Bool
    }

    private func libraryTemplate() -> CPListTemplate {
        let title = AppLocalization.string("Library")
        let navigation: CPListSection
        let destinations: [LibrarySection] = [.following, .saved, .downloaded]
        if #available(iOS 26, *) {
            let tiles = destinations.map { section in
                CPListImageRowItemCondensedElement(image: symbol(section.icon), imageShape: .roundedRectangle,
                                                   title: AppLocalization.string(section.title), subtitle: nil, accessorySymbolName: nil)
            }
            let shortcuts = CPListImageRowItem(text: nil, condensedElements: tiles, allowsMultipleLines: true)
            shortcuts.listImageRowHandler = { [weak self] _, index, done in
                if destinations.indices.contains(index) { self?.open(destinations[index]) }
                done()
            }
            navigation = CPListSection(items: [shortcuts])
        } else {
            let items = destinations.map { section in
                row(AppLocalization.string(section.title), image: symbol(section.icon)) { [weak self] in self?.open(section) }
            }
            navigation = CPListSection(items: items)
        }
        let list = CPListTemplate(title: title, sections: [navigation])
        var previous: [PreviewItem]?
        observe(list) { owner, list in
            let preview = owner.latestEpisodes(limit: min(2, CPMaximumNumberOfGridImages))
            let items = preview.map { episode in
                PreviewItem(episode: episode, status: CarPlayEpisodeStatus(episode: episode, player: owner.player),
                            artwork: owner.cover(for: episode),
                            playing: owner.player.current?.id == episode.id && owner.player.playing)
            }
            guard items != previous else { return }
            previous = items
            let section = owner.shelfSection(.latest, preview: preview) ?? CPListSection(items: [
                owner.row(AppLocalization.string("Latest Episodes")) { [weak owner] in owner?.openShelf(.latest) }
            ])
            list.updateSections([navigation, section])
        }
        return list
    }

    private func open(_ section: LibrarySection) {
        switch section {
        case .following:
            let page = Page()
            push(list(title: AppLocalization.string(section.title)) { owner, list in
                let shows = owner.library.followedShows.sorted(by: Show.alphabetical)
                list.emptyViewTitleVariants = [AppLocalization.string("No Followed Shows")]
                let items = owner.paged(shows, page: page, item: owner.showRow)
                list.updateSections([CPListSection(items: items)])
            })
        case .saved: openShelf(.saved)
        case .downloaded: openShelf(.downloaded)
        case .history: break
        }
    }

    private func openShelf(_ shelf: Shelf) {
        let filter: PlayedFilter? = switch shelf {
        case .latest, .show: PlayedFilter()
        default: nil
        }
        let showLoad = LoadState()
        let archiveShow: Show?
        switch shelf {
        case .show(let show): archiveShow = show
        case .home(.investigation(let id)):
            let showID = library.home.investigations.first { $0.id == id }?.showID
            archiveShow = library.shows.first { $0.id == showID }
        default: archiveShow = nil
        }
        if let archiveShow { load(archiveShow, state: showLoad) }
        push(list(title: shelf.title(in: library)) { owner, list in
            let rows = owner.episodes(in: shelf)
            var retry: CPListItem?
            var empty: LocalizedStringResource = "No Episodes Yet"
            switch shelf {
            case .saved: empty = "No Saved Episodes"
            case .downloaded: empty = "No Downloaded Episodes"
            case .show, .home(.investigation):
                if let show = archiveShow, owner.library.episodes[show.id] == nil {
                    if let error = showLoad.error {
                        retry = owner.row(AppLocalization.string("Retry Loading Episodes"), detail: error) { [weak owner] in
                            owner?.load(show, state: showLoad)
                        }
                    } else { empty = "Loading episodes…" }
                }
            case .latest:
                if let error = owner.loadState.error {
                    retry = owner.row(AppLocalization.string("Retry Loading Episodes"), detail: error) { [weak owner] in owner?.loadArchive() }
                } else if owner.library.busy || !owner.library.archiveReady { empty = "Loading episodes…" }
            default: break
            }
            let limit = owner.homeLimits.items
            let episodeLimit = max(0, limit - (filter == nil ? 0 : 1) - (retry == nil ? 0 : 1))
            let hidesPlayed = filter?.hidesPlayed == true
            let visible = rows.lazy.filter { !hidesPlayed || !owner.player.isFinished($0) }
            var items: [CPListItem] = visible.prefix(episodeLimit).map { owner.episodeRow($0, shelf: shelf) }
            if limit > 0, let filter {
                var detail: String?
                if retry == nil, visible.isEmpty {
                    detail = AppLocalization.string(rows.isEmpty ? empty : "No Unplayed Episodes")
                }
                items.insert(filter.row(detail: detail), at: 0)
            }
            if items.count < limit, let retry { items.append(retry) }
            list.emptyViewTitleVariants = [AppLocalization.string(empty)]
            list.updateSections([CPListSection(items: items)])
        })
    }

    private func load(_ show: Show, state: LoadState) {
        state.error = nil
        Task {
            do { try await library.load(show) }
            catch { state.error = LibraryError.message(for: error) }
        }
    }

    private func paged<T>(_ values: [T], page: Page, item: (T) -> CPListItem) -> [CPListItem] {
        let size = max(1, min(30, CPListTemplate.maximumItemCount - 2))
        let index = min(page.index, max(0, values.count - 1) / size)
        let start = index * size
        var rows = values.dropFirst(start).prefix(size).map(item)
        if index > 0 {
            rows.insert(row(AppLocalization.string("Previous Page"), image: symbol("chevron.backward")) { page.index = index - 1 }, at: 0)
        }
        if start + size < values.count {
            rows.append(row(AppLocalization.string("Next Page")) { page.index = index + 1 })
        }
        return rows
    }

    private func shelfSection(_ shelf: Shelf, preview supplied: [Episode]? = nil) -> CPListSection? {
        let preview = supplied ?? Array(episodes(in: shelf).prefix(min(2, CPMaximumNumberOfGridImages)))
        guard !preview.isEmpty else { return nil }
        let title = shelf.title(in: library)
        guard #available(iOS 26, *) else {
            // Earlier image rows cannot reliably show both an episode title and listening status.
            let more = CPButton(image: symbol("chevron.forward")) { [weak self] _ in self?.openShelf(shelf) }
            return CPListSection(items: preview.map { episodeRow($0, shelf: shelf) }, header: title, headerSubtitle: nil,
                                 headerImage: nil, headerButton: more, sectionIndexTitle: nil)
        }

        let statuses = preview.map { CarPlayEpisodeStatus(episode: $0, player: player) }
        let addresses = preview.map { cover(for: $0) }
        let cached = addresses.map { artwork.cached($0) }
        func card(at index: Int, image: UIImage) -> CPListImageRowItemCardElement {
            let status = statuses[index]
            let title = preview[index].name
            let subtitle = status.subtitle()
            if #available(iOS 26.4, *) {
                // Thumbnail cards place native labels over the image. Keep the whole
                // visual stack in the thumbnail and expose the same text to VoiceOver.
                let image = CarPlayArtwork.episodeCard(image, title: title, status: status)
                let element = CPListImageRowItemCardElement(thumbnail: CPThumbnailImage(image: image),
                                                            title: nil, subtitle: nil, tintColor: nil)
                element.accessibilityLabel = [title, subtitle].compactMap { $0 }.joined(separator: ", ")
                return element
            }
            return CPListImageRowItemCardElement(image: status.cover(image, showProgress: true),
                                                 showsImageFullHeight: false, title: title, subtitle: subtitle, tintColor: nil)
        }
        var elements = preview.indices.map { card(at: $0, image: cached[$0] ?? artwork.placeholder) }
        let row = CPListImageRowItem(text: title, cardElements: elements, allowsMultipleLines: true)
        let missing = addresses.indices.filter { cached[$0] == nil && addresses[$0] != nil }
        if !missing.isEmpty {
            Task { [weak row, artwork] in
                var changed = false
                for index in missing {
                    guard row != nil else { return }
                    if let image = await artwork.image(at: addresses[index]) {
                        elements[index] = card(at: index, image: image)
                        changed = true
                    }
                }
                if changed { row?.elements = elements }
            }
        }
        row.handler = { [weak self] _, done in self?.openShelf(shelf); done() }
        row.listImageRowHandler = { [weak self] _, index, done in
            if preview.indices.contains(index) { self?.play(preview[index].id, from: shelf) }
            done()
        }
        return CPListSection(items: [row])
    }

    private func episodeRow(_ episode: Episode, shelf: Shelf) -> CPListItem {
        let status = CarPlayEpisodeStatus(episode: episode, player: player)
        let item = CPListItem(text: episode.name, detailText: status.subtitle(),
                              image: status.cover(artwork.placeholder), accessoryImage: nil, accessoryType: .none)
        if status.progress > 0 { item.playbackProgress = status.progress }
        item.isPlaying = player.current?.id == episode.id && player.playing
        artwork.load(cover(for: episode)) { [weak item] in item?.setImage(status.cover($0)) }
        item.handler = { [weak self] _, done in self?.play(episode.id, from: shelf); done() }
        return item
    }

    private func play(_ id: String, from shelf: Shelf) {
        let rows = episodes(in: shelf)
        guard let selected = rows.first(where: { $0.id == id }) else { return }
        let episode = library.session.isAvailable ? library.session.withCurrentAccess(selected) : selected
        guard !episode.locked else { return }
        if player.current?.id != id || (!player.canPause && !player.loading) {
            player.toggle(episode, from: shelf.source, following: player.candidates(after: episode, from: shelf.source, in: rows))
        }
        push(CPNowPlayingTemplate.shared)
    }

    private func row(_ text: String, detail: String? = nil, image: UIImage? = nil, action: @escaping () -> Void) -> CPListItem {
        let item = CPListItem(text: text, detailText: detail, image: image, accessoryImage: nil, accessoryType: .disclosureIndicator)
        item.handler = { _, done in action(); done() }
        return item
    }

    private func symbol(_ name: String) -> UIImage { UIImage(systemName: name) ?? artwork.placeholder }

    private func cover(for episode: Episode) -> String? { episode.artwork ?? library.show(for: episode)?.artwork }
}
