import Foundation
import SwiftDownloadCore

/// C3 剧集页 ViewModel：缓存先显示，接口后台刷新；下载状态从共享 DownloadService 回流。
final class DramaDetailViewModel: ObservableObject {
    @Published private(set) var drama: SDCachedDrama?
    @Published private(set) var isLoading = false
    @Published private(set) var isFetchingLinks = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var episodeErrors: [Int: String] = [:]
    @Published private(set) var episodeStates: [Int: SDTaskSnapshot.State] = [:]

    private let target: SDDramaTarget
    private let downloads: DownloadService
    private var loadGeneration = 0
    private var downloadGeneration = 0

    init(target: SDDramaTarget, downloads: DownloadService) {
        self.target = target
        self.downloads = downloads
        downloads.onEpisodeStatus = { [weak self] status in
            self?.apply(status)
        }
    }

    func load() {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let cached = SDDramaCache.load(site: self.target.site, dramaID: self.target.dramaID)
            self.publish(cached, generation: generation)
            do {
                let session = SDDramaSession(target: self.target)
                try session.fetchInfo()
                let fresh = SDDramaCache.load(site: self.target.site, dramaID: self.target.dramaID)
                self.publish(fresh ?? cached, generation: generation, finish: true)
            } catch {
                let message = (error as? SDDramaAPIError)?.diagnostic ?? error.localizedDescription
                self.publishError(message, hasCache: cached != nil, generation: generation)
            }
        }
    }

    func downloadEpisode(_ episode: SDCachedEpisode) {
        enqueue([episode])
    }

    func downloadAll() {
        guard let drama else { return }
        let candidates = drama.episodes
            .filter { $0.playable && !$0.downloaded && episodeStates[$0.sort] == nil }
            .sorted { $0.sort < $1.sort }
        guard !candidates.isEmpty else { return }
        enqueue(candidates, all: true)
    }

    private func enqueue(_ episodes: [SDCachedEpisode], all: Bool = false) {
        guard let drama else { return }
        downloadGeneration += 1
        let generation = downloadGeneration
        if all { isFetchingLinks = true }
        for episode in episodes {
            episodeErrors[episode.sort] = nil
            episodeStates[episode.sort] = .waiting
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            for episode in episodes {
                do {
                    let session = SDDramaSession(target: self.target)
                    let url = try session.freshVideoURL(for: episode.id)
                    let started = self.downloads.startEpisode(
                        url: url,
                        title: "第\(episode.sort)集",
                        seriesName: drama.name ?? "未命名剧集",
                        episodeSort: episode.sort,
                        site: self.target.site,
                        dramaID: self.target.dramaID,
                        episodeID: episode.id)
                    if !started {
                        self.reportEpisodeError(episode.sort, "任务已在队列中", generation: generation)
                    }
                } catch {
                    let message = (error as? SDDramaAPIError)?.diagnostic ?? error.localizedDescription
                    self.reportEpisodeError(episode.sort, message, generation: generation)
                }
            }
            if all {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.downloadGeneration == generation else { return }
                    self.isFetchingLinks = false
                }
            }
        }
    }

    private func apply(_ status: DownloadService.EpisodeStatus) {
        episodeStates[status.episode.sort] = status.snapshot.state
        if case .failed(let message) = status.snapshot.state {
            episodeErrors[status.episode.sort] = message
        }
        if case .done = status.snapshot.state, var current = drama {
            if let index = current.episodes.firstIndex(where: { $0.id == status.episode.episodeID }) {
                current.episodes[index].downloaded = true
                drama = current
            }
        }
    }

    private func publish(_ value: SDCachedDrama?, generation: Int, finish: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            if let value { self.drama = value }
            if finish { self.isLoading = false }
        }
    }

    private func publishError(_ message: String, hasCache: Bool, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            self.errorMessage = hasCache ? "刷新失败，已显示本地缓存：\(message)" : message
            self.isLoading = false
        }
    }

    private func reportEpisodeError(_ sort: Int, _ message: String, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.downloadGeneration == generation else { return }
            self.episodeErrors[sort] = message
            self.episodeStates[sort] = .failed(message: message)
        }
    }
}
