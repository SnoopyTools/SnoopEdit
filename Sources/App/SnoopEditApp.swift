import AVFoundation
import SwiftUI

@main
struct SnoopEditApp: App {
    init() {
        FontLibrary.loadImported()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if ProcessInfo.processInfo.arguments.contains(where: { $0 == "--selftest" || $0 == "--uitest" }) { SelfTestView() } else { HomeView() }
            }
            .tint(Suite.cyan)
            .preferredColorScheme(.dark)
        }
    }
}
