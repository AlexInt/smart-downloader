import Foundation
import Darwin

// Only synthetic fixture paths are used by this isolated process.
enum DownloadEngine {
    static let downloadsDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"]!, isDirectory: true)
}
let server = LocalMediaServer(preferredPorts: [])
server.start { port in
    print("TEST_PORT=\(port)")
    fflush(stdout)
}
RunLoop.main.run()
