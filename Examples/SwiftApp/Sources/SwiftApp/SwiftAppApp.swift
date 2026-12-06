import BarrelKit
import SwiftUI

@main
struct SwiftAppApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    .windowResizability(.contentSize)
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

  func applicationDidFinishLaunching(_ notification: Notification) {
    let environment = ProcessInfo.processInfo.environment

    do {
      try BarrelKit.shared.initialize(
        InitConfig(
          projectToken: environment["BARREL_PROJECT_TOKEN"] ?? "example-placeholder-project-token",
          debug: true,
          updates: Updates.Config(
            updateFeedURL: environment["BARREL_UPDATE_FEED_URL"]
          )
        )
      )
    } catch {
      print("[SwiftApp] BarrelKit.initialize failed: \(error)")
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    BarrelKit.shared.updates.applicationShouldTerminate() ? .terminateNow : .terminateLater
  }
}
