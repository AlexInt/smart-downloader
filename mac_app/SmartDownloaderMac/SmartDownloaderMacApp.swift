import SwiftUI
import SwiftDownloadCore

@main
struct SmartDownloaderMacApp: App {
    @State private var address = ""
    @State private var command: BrowserCommand?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var statusText = ""
    @State private var showDownloads = false
    @State private var downloads = DownloadService()
    @State private var dramaTarget: DramaTargetBox?

    var body: some Scene {
        WindowGroup("观影") {
            BrowserView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText,
                downloads: downloads,
                onShowDownloads: { showDownloads = true },
                onOpenDrama: { target in dramaTarget = DramaTargetBox(target: target) }
            )
            .frame(minWidth: 800, minHeight: 500)
            .sheet(isPresented: $showDownloads) {
                DownloadsPanel()
                    .frame(minWidth: 340, minHeight: 420)
            }
            .sheet(item: $dramaTarget) { box in
                DramaDetailView(target: box.target, downloads: downloads)
                    .frame(minWidth: 760, minHeight: 560)
            }
            .onAppear {
                SDDramaDatabase.ensureMigrated(dbURL: SDDramaDatabase.dbURL())
                DownloadPreferences.cleanOnLaunch()
            }
        }
        .defaultSize(width: 1100, height: 720)
    }
}

private struct DramaTargetBox: Identifiable {
    let target: SDDramaTarget
    var id: String { "\(target.site)#\(target.dramaID)" }
}
