# Barrel for Swift

[![CI](https://github.com/barrelsystems/sdk-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/barrelsystems/sdk-swift/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

See which versions your installations run and what happens during updates.
Barrel uses Sparkle in your macOS app. Your appcast, artifacts and signing keys
stay with you. Requires macOS 13 or later and Swift 6.

[Integration guide](https://barrel.codes/docs/sdk/swift/) · [Documentation](https://barrel.codes/docs/)

## Install

Add the published beta to your Swift package dependencies, then add the
`BarrelKit` product to your app target:

```swift
.package(url: "https://github.com/barrelsystems/sdk-swift", exact: "0.1.0-beta.1")
```

The example below follows current source; the published beta predates the
observation-only integration. The integration guide identifies the source
installation to use after these changes merge, before the next SDK release.

## Connect your app

Keep Sparkle's feed and public verification key in your app's `Info.plist`.
Initialize on the main actor during startup with a Project Token from the
[console](https://console.barrel.codes):

```swift
import BarrelKit

try BarrelKit.shared.initialize(InitConfig(projectToken: "your-project-token"))
```

Forward the application delegate's termination decision so an update can finish:

```swift
func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
  BarrelKit.shared.updates.applicationShouldTerminate() ? .terminateNow : .terminateLater
}
```

Launch your app, then open **Fleet** to confirm its version and last seen.
Barrel owns the Sparkle update flow and schedules checks; downloads are automatic
by default. Use its update utility instead of starting another Sparkle controller.
Reporting failures do not block native updates.

## Next steps

- [Configure your appcast, check interval and update UI](https://barrel.codes/docs/sdk/swift/)
- [Register a release after your pipeline uploads it](https://barrel.codes/docs/release-intelligence/first-release/)
- [Investigate installations and update history](https://barrel.codes/docs/release-intelligence/fleet/)
- [Swift application example](Examples/SwiftApp)
- [Troubleshooting](https://barrel.codes/docs/release-intelligence/troubleshooting/)

## Contribute and get help

[Report a problem](https://github.com/barrelsystems/sdk-swift/issues) ·
[Contributing](CONTRIBUTING.md) · [Apache-2.0](LICENSE)
