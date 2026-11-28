import SwiftUI

@main
struct SmartDownloaderMacApp: App {
    @State private var address = ""
    @State private var command: BrowserCommand?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var statusText = ""

    var body: some Scene {
        WindowGroup("Smart Downloader") {
            BrowserView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText
            )
            .frame(minWidth: 800, minHeight: 500)
        }
        .defaultSize(width: 1100, height: 720)
    }
}
