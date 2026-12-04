//
//  AnimeViewController.swift
//  BilibiliLive
//

import AVFoundation
import SnapKit
import UIKit

class AnimeViewController: UIViewController, BLTabBarContentVCProtocol {
    private static let refreshInterval: TimeInterval = 30 * 60
    /// How many cards to add on reaching the bottom, at least.
    private static let batch = 24
    /// This many years in a row with nothing listed means there is nothing older.
    private static let emptyYearLimit = 5

    private let collectionVC = FeedCollectionViewController()
    /// The years on the grid, which runs from the newest to the oldest.
    private var catalogs = [Int: AnimeCatalog]()
    private var shows = [AnimeShow]()
    private var loadTask: Task<Void, Never>?
    private var needsRefresh = false
    private var needsMore = false
    private var refreshedAt: Date?
    private var checkedAt = [String: Date]()

    private var currentYear: Int {
        return Calendar(identifier: .gregorian).component(.year, from: Date())
    }

    private var hasReachedFirstYear: Bool {
        let oldest = catalogs.keys.sorted().prefix(Self.emptyYearLimit)
        return oldest.count == Self.emptyYearLimit && oldest.allSatisfy { catalogs[$0]?.entries.isEmpty == true }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: AnimeHistory.didChange, object: nil)
        collectionVC.styleOverride = .normal
        collectionVC.show(in: self)
        collectionVC.didSelect = { [weak self] data in
            // Look the show up again, as more of its entries may have been found since the card was made.
            guard let self, let key = (data as? AnimeShow)?.key,
                  let show = shows.first(where: { $0.key == key })
            else { return }
            present(AnimeDetailViewController(show: show), animated: true)
        }
        collectionVC.didLongPress = { [weak self] data in
            guard let show = data as? AnimeShow else { return }
            self?.showOptions(for: show)
        }
        collectionVC.loadMore = { [weak self] in
            self?.needsMore = true
            self?.load()
        }
        // Put what is cached on screen right away.
        for year in [currentYear, currentYear - 1] {
            catalogs[year] = AnimeCatalog.cached(year: year)
        }
        showCatalog()
        reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let refreshedAt, -refreshedAt.timeIntervalSinceNow < Self.refreshInterval {
            checkForNewEpisodes()
        } else {
            reloadData()
        }
    }

    func reloadData() {
        needsRefresh = true
        load()
    }

    /// Does the requested refreshing and extending, one at a time.
    private func load() {
        guard loadTask == nil else { return }
        loadTask = Task {
            do {
                while needsRefresh || needsMore {
                    if needsRefresh {
                        needsRefresh = false
                        try await refresh()
                    } else {
                        needsMore = false
                        try await extend(by: Self.batch)
                        collectionVC.resetLoading()
                    }
                    checkForNewEpisodes()
                }
                loadTask = nil
            } catch {
                loadTask = nil
                needsRefresh = false
                needsMore = false
                // So that scrolling to the bottom tries again.
                collectionVC.resetLoading()
                // With a list already on screen there is nothing to interrupt for.
                guard shows.isEmpty else { return }
                showLoadError(error) { [weak self] in self?.reloadData() }
            }
        }
    }

    /// Brings the years on the grid up to date, and makes sure there are enough of them to fill it.
    private func refresh() async throws {
        // Years before last hardly change, so reading them once, on scrolling there, is enough.
        let oldest = max(catalogs.keys.min() ?? currentYear, currentYear - 1)
        for year in stride(from: currentYear, through: oldest, by: -1) {
            try await update(year: year)
        }
        // Early in January the new year alone has next to nothing.
        if shows.count < Self.batch {
            try await extend(by: Self.batch - shows.count)
        }
        guard !shows.isEmpty else { throw AnimeSiteError.noContent }
        refreshedAt = Date()
    }

    /// Adds older years until there are `count` more shows.
    private func extend(by count: Int) async throws {
        let target = shows.count + count
        while shows.count < target, !hasReachedFirstYear {
            try await update(year: (catalogs.keys.min() ?? currentYear + 1) - 1)
        }
    }

    private func update(year: Int) async throws {
        if catalogs[year] == nil, let cached = AnimeCatalog.cached(year: year) {
            catalogs[year] = cached
            showCatalog()
        }
        let updated = try await AnimeCatalog.updated(from: catalogs[year], year: year) { partial in
            // Show something early on an empty screen. Otherwise redraw once, when the year is complete.
            guard shows.count < Self.batch else { return }
            catalogs[year] = partial
            showCatalog()
        }
        // Nothing at all for a year that had entries is more likely a broken page.
        guard !updated.entries.isEmpty || catalogs[year]?.entries.isEmpty != false else { return }
        catalogs[year] = updated
        updated.save()
        showCatalog()
    }

    private func showCatalog() {
        shows = AnimeCatalog.shows(in: catalogs.values.sorted { $0.year > $1.year })
        let hidden = AnimeHistory.hidden
        collectionVC.displayDatas = shows.filter { hidden[$0.key] == nil }
    }

    private func showOptions(for show: AnimeShow) {
        let alert = UIAlertController(title: show.title, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "隐藏这部节目", style: .destructive) { [weak self] _ in
            AnimeHistory.hide(show)
            self?.showCatalog()
        })
        if !AnimeHistory.hidden.isEmpty {
            alert.addAction(UIAlertAction(title: "恢复已隐藏的节目（\(AnimeHistory.hidden.count)）", style: .default) { [weak self] _ in
                self?.showHiddenShows()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func showHiddenShows() {
        let alert = UIAlertController(title: "选择要恢复的节目", message: nil, preferredStyle: .actionSheet)
        for (key, title) in AnimeHistory.hidden.sorted(by: { $0.value < $1.value }) {
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                AnimeHistory.unhide(key: key)
                self?.showCatalog()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// The list pages lag behind on episode counts, so ask each watched show's own pages.
    private func checkForNewEpisodes() {
        for show in shows where AnimeHistory.record(key: show.key) != nil && AnimeHistory.hidden[show.key] == nil {
            if let date = checkedAt[show.key], -date.timeIntervalSinceNow < Self.refreshInterval { continue }
            checkedAt[show.key] = Date()
            Task {
                guard let sources = try? await AnimeSite.sources(showIDs: show.ids) else {
                    checkedAt[show.key] = nil
                    return
                }
                AnimeHistory.updateLatest(key: show.key, latest: sources.latestEpisode)
            }
        }
    }

    @objc private func historyChanged() {
        collectionVC.reconfigureItems()
    }
}

class AnimeDetailViewController: UIViewController {
    private let show: AnimeShow
    private var sources = [AnimeSource]()
    private var episodes = [AnimeEpisode]()

    private let titleLabel = UILabel()
    private let sourceControl = UISegmentedControl()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        return [collectionView]
    }

    init(show: AnimeShow) {
        self.show = show
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: AnimeHistory.didChange, object: nil)
        let background = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        view.addSubview(background)
        background.snp.makeConstraints { $0.edges.equalToSuperview() }

        titleLabel.text = show.title
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.textAlignment = .center
        view.addSubview(titleLabel)
        titleLabel.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide)
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }

        sourceControl.addTarget(self, action: #selector(sourceChanged), for: .valueChanged)
        view.addSubview(sourceControl)
        sourceControl.snp.makeConstraints { make in
            make.top.equalTo(titleLabel.snp.bottom).offset(30)
            make.centerX.equalToSuperview()
            make.leading.greaterThanOrEqualTo(view.safeAreaLayoutGuide)
        }

        collectionView.register(BLTextOnlyCollectionViewCell.self, forCellWithReuseIdentifier: "episode")
        collectionView.dataSource = self
        collectionView.delegate = self
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.top.equalTo(sourceControl.snp.bottom).offset(30)
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
            make.bottom.equalToSuperview()
        }

        loadSources()
    }

    private func loadSources() {
        Task {
            do {
                sources = try await AnimeSite.sources(showIDs: show.ids)
                AnimeHistory.updateLatest(key: show.key, latest: sources.latestEpisode)
                sourceControl.removeAllSegments()
                for (index, source) in sources.enumerated() {
                    sourceControl.insertSegment(withTitle: source.title, at: index, animated: false)
                }
                sourceControl.selectedSegmentIndex = sources.preferredIndex
                sourceChanged()
                collectionView.layoutIfNeeded()
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
            } catch {
                showLoadError(error) { [weak self] in self?.loadSources() }
            }
        }
    }

    @objc private func sourceChanged() {
        guard sources.indices.contains(sourceControl.selectedSegmentIndex) else { return }
        episodes = sources[sourceControl.selectedSegmentIndex].episodes
        collectionView.reloadData()
    }

    @objc private func historyChanged() {
        // Reconfiguring rather than reloading keeps the focus where it is.
        collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems)
    }

    private func makeLayout() -> UICollectionViewLayout {
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / 6),
                                                                             heightDimension: .fractionalHeight(1)))
        item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                                                          heightDimension: .absolute(100)),
                                                       repeatingSubitem: item,
                                                       count: 6)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 40
        section.contentInsets = NSDirectionalEdgeInsets(top: 20, leading: 0, bottom: 60, trailing: 0)
        return UICollectionViewCompositionalLayout(section: section)
    }
}

extension AnimeDetailViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return episodes.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "episode", for: indexPath) as! BLTextOnlyCollectionViewCell
        let episode = episodes[indexPath.item]
        let watched = AnimeHistory.record(key: show.key)?.watched.contains(episode.number) == true
        cell.titleLabel.text = watched ? "✓ \(episode.title)" : episode.title
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let player = AnimePlayerViewController(showKey: show.key, episode: episodes[indexPath.item], latest: sources.latestEpisode)
        present(player, animated: true)
    }
}

class AnimePlayerViewController: CommonPlayerViewController {
    private let showKey: String
    private let episode: AnimeEpisode
    private let latest: Int
    private let playPlugin = URLPlayPlugin()
    private var loadTask: Task<Void, Never>?

    init(showKey: String, episode: AnimeEpisode, latest: Int) {
        self.showKey = showKey
        self.episode = episode
        self.latest = latest
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addPlugin(plugin: playPlugin)
        addPlugin(plugin: AnimeWatchPlugin { [showKey, episode, latest] in
            AnimeHistory.markWatched(key: showKey, episode: episode.number, latest: latest)
        })
        loadTask = Task {
            do {
                let url = try await AnimeSite.videoURL(episode: episode)
                let adSkipper = await AnimeAdSkipper.load(url: url)
                guard !Task.isCancelled else { return }
                playPlugin.resourceLoaderDelegate = adSkipper
                playPlugin.play(urlString: adSkipper == nil ? url : AnimeAdSkipper.playlistURL)
            } catch {
                guard !Task.isCancelled else { return }
                showErrorAlertAndExit(message: error.localizedDescription)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Otherwise a slow request could start playback after the player is gone.
        if isBeingDismissed {
            loadTask?.cancel()
        }
    }

    override func playerDidFail(player: AVPlayer) {
        showErrorAlertAndExit(message: player.currentItem?.error?.localizedDescription ?? "请换一条线路试试")
    }
}

private extension UIViewController {
    func showLoadError(_ error: Error, retry: @escaping () -> Void) {
        let alert = UIAlertController(title: "加载失败", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { _ in retry() })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }
}
