import SwiftUI

@main
struct SmartDownloaderMacApp: App {
    @State private var address = ""
    @State private var command: BrowserCommand?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var statusText = ""
    @State private var showDownloads = false

    var body: some Scene {
        WindowGroup("观影") {
            BrowserView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText,
                onShowDownloads: { showDownloads = true }
            )
            .frame(minWidth: 800, minHeight: 500)
            .sheet(isPresented: $showDownloads) {
                DownloadsPanel()
                    .frame(minWidth: 340, minHeight: 420)
            }
            .onAppear { DownloadPreferences.cleanOnLaunch() }
        }
        .defaultSize(width: 1100, height: 720)
    }
}
