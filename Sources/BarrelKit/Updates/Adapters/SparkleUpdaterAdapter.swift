import Foundation
import Sparkle

/// Owns Sparkle's updater entirely. Implements `SPUUserDriver` itself,
/// headlessly, rather than being a passive `SPUUpdaterDelegate`-only
/// observer -- the latter loses byte-level progress and checking signals.
@MainActor
final class SparkleUpdaterAdapter: NSObject {
  private var updater: SPUUpdater!
  private var feedURLOverride: String?
  private let checkForUpdatesOverride: (() -> Void)?
  private let bufferedFactsStore: BufferedFactsStore

  private var state: Updates.State = .idle
  // Local checking activity must never replace the last installation state
  // reported in check-ins or buffered facts.
  private var reportableState: Updates.State = .idle
  private var reportableRevision: UInt64 = 0
  private var lastError: Updates.Failure?
  private var reportedDriverError: NSError?
  private var targetVersion: String?
  private var onStateChangeListeners: [(Updates.State) -> Void] = []
  private var onReportableStateChangeListeners: [(Updates.State) -> Void] = []
  private var onUpdateErrorListeners: [(Updates.Failure) -> Void] = []

  // Stored replies: full-wrap means the host's own pre-action-check gates
  // *when* these fire, not Sparkle's own automatic timing.
  private var pendingUpdateReply: ((SPUUserUpdateChoice) -> Void)?
  private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?

  // Sparkle gives bytes, never a percentage -- accumulated here to derive one.
  private var expectedContentLength: UInt64 = 0
  private var receivedContentLength: UInt64 = 0

  init(
    hostBundle: Bundle, bufferedFactsStore: BufferedFactsStore, checkForUpdates: (() -> Void)? = nil
  ) {
    self.checkForUpdatesOverride = checkForUpdates
    self.bufferedFactsStore = bufferedFactsStore
    super.init()

    updater = SPUUpdater(
      hostBundle: hostBundle, applicationBundle: hostBundle, userDriver: self, delegate: self)

    try? updater.start()
  }

  func setFeedURL(_ url: String) {
    feedURLOverride = url
  }

  private func setState(_ newState: Updates.State) {
    let knownTarget = targetVersion

    // Every cycle-ending state leaves no update still pending apply, so
    // a stale target version can never carry into an unrelated later one.
    switch newState {
    case .idle, .updateCancelled, .failed:
      targetVersion = nil
    default:
      break
    }

    state = newState

    if case .checking = newState {
      // Local activity only -- never buffered, never reportable.
    } else {
      reportableState = newState
      reportableRevision += 1

      Task {
        if let knownTarget { await bufferedFactsStore.recordTargetVersion(knownTarget) }

        await bufferedFactsStore.recordUpdateState(newState)
        for listener in onReportableStateChangeListeners { listener(newState) }
      }
    }

    for listener in onStateChangeListeners { listener(newState) }
  }

  func checkForUpdates() {
    switch state {
    case .idle, .failed, .updateCancelled: break
    default: return
    }

    if let checkForUpdatesOverride { checkForUpdatesOverride() } else { updater.checkForUpdates() }
  }

  /// Records an internal defect and no-ops if nothing is `available` yet
  /// -- the host is expected to gate this itself, so reaching here means
  /// the host's own pre-action check was bypassed.
  func downloadUpdate() {
    guard let reply = pendingUpdateReply else {
      InternalDefects.record("adapter:download-before-available")

      return
    }

    reply(.install)
    pendingUpdateReply = nil
  }

  /// The caller must await the applying sync before `quitAndInstall()`
  /// can trigger process teardown.
  func markApplying() {
    setState(.applying)
  }

  /// Records an internal defect and no-ops if nothing has `downloaded`
  /// yet -- the host is expected to gate this itself, so reaching here
  /// means the host's own pre-action check was bypassed.
  func quitAndInstall() {
    guard let reply = pendingInstallReply else {
      InternalDefects.record("adapter:install-before-downloaded")

      return
    }

    reply(.install)
    pendingInstallReply = nil
  }

  func getUpdateState() -> Updates.State { state }

  /// What a check-in actually reports -- excludes `.checking`. Use this,
  /// never `getUpdateState()`, anywhere the result crosses the wire.
  func getReportableUpdateState() -> Updates.State { reportableState }

  func getReportableStateRevision() -> UInt64 { reportableRevision }

  func getLastUpdateError() -> Updates.Failure? { lastError }

  /// The version currently available/downloaded, if any -- `nil` before
  /// `showUpdateFound` has ever fired.
  func getTargetVersion() -> String? { targetVersion }

  /// Host-control registers its own listener here; `BarrelKit.onStateChange`
  /// registers the host app's, so this must support more than one.
  func onStateChange(_ listener: @escaping (Updates.State) -> Void) {
    onStateChangeListeners.append(listener)
  }

  /// Excludes local `.checking` activity from the state-sync listener.
  func onReportableStateChange(_ listener: @escaping (Updates.State) -> Void) {
    onReportableStateChangeListeners.append(listener)
  }

  /// Fires exactly once per newly-recorded failure, from `applyFailure`'s
  /// single shared tail end -- never replayed on a later `onStateChange`
  /// call that happens to still observe `.failed`.
  func onUpdateError(_ listener: @escaping (Updates.Failure) -> Void) {
    onUpdateErrorListeners.append(listener)
  }

  /// Fills `lastError` from the most recent buffered `updateError` fact on a
  /// fresh process start, before a check-in has run -- otherwise a crash
  /// right after a failure would make `getLastUpdateError()` look clean.
  func hydrateLastErrorFromBufferedFacts() async {
    guard lastError == nil else { return }

    let mostRecent = await bufferedFactsStore.snapshot().compactMap {
      fact -> (Updates.Failure, String)? in
      guard case .updateError(let failure, _, let lastObservedAt, _, _, _, _) = fact else {
        return nil
      }

      return (failure, lastObservedAt)
    }.max { $0.1 < $1.1 }?.0

    guard let mostRecent else { return }

    // Recompute `title`, same as `buildFailureState` does, rather than
    // trusting whatever the buffered fact happened to carry.
    lastError = Updates.Failure(
      phase: mostRecent.phase, failureMode: mostRecent.failureMode,
      title: resolveFailureTitle(mostRecent.failureMode), platform: mostRecent.platform,
      errorCode: mostRecent.errorCode)
  }
}

extension SparkleUpdaterAdapter: SPUUpdaterDelegate {
  func feedURLString(for updater: SPUUpdater) -> String? {
    feedURLOverride
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    let nativeError = error as NSError

    // Sparkle can report the same error to the user driver and delegate.
    // Its completion callback must not count that one failure twice.
    if reportedDriverError === nativeError {
      reportedDriverError = nil

      return
    }

    reportedDriverError = nil
    recordFailure(error)
  }
}

extension SparkleUpdaterAdapter: SPUUserDriver {
  func show(
    _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
  ) {
    // Full-wrap: this SDK's own cadence drives every check explicitly --
    // there is no separate "ask permission to auto-check" UX to show.
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
  }

  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
    setState(.checking)
  }

  func showUpdateFound(
    with appcastItem: SUAppcastItem, state updateState: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    handleUpdateFound(
      version: appcastItem.displayVersionString, releaseNotes: appcastItem.itemDescription,
      reply: reply)
  }

  // The native update-state argument cannot be constructed outside Sparkle.
  // Keep its event's normalized values separate from that opaque argument.
  func handleUpdateFound(
    version: String, releaseNotes: String?, reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    pendingUpdateReply = reply
    targetVersion = version
    setState(.available(releaseNotes: releaseNotes))
  }

  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
    recordFailure(error)
  }

  /// Sparkle delivers this with a generic `SUNoUpdateError`, but its
  /// `userInfo` reason can mean the host can never take an update that
  /// exists -- a genuine failure; every other reason stays idle.
  func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
    reportedDriverError = error as NSError

    if let rawReason = (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? Int,
      let reason = SPUNoUpdateFoundReason(rawValue: OSStatus(rawReason)),
      let (phase, failureMode) = mapSparkleNoUpdateFoundReason(reason)
    {
      applyFailure(
        phase: phase, failureMode: failureMode, errorCode: noUpdateFoundReasonCaseName(reason))

      acknowledgement()

      return
    }

    setState(.idle)
    acknowledgement()
  }

  func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    reportedDriverError = error as NSError
    recordFailure(error)
    acknowledgement()
  }

  func showDownloadInitiated(cancellation: @escaping () -> Void) {
    expectedContentLength = 0
    receivedContentLength = 0
    setState(.downloading(progress: nil))
  }

  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
    // Stored fields can't live in this extension, so this and the next
    // method route through the class's own stateful helpers below.
    setExpectedContentLength(expectedContentLength)
  }

  func showDownloadDidReceiveData(ofLength length: UInt64) {
    accumulateReceivedContentLength(length)
  }

  func showDownloadDidStartExtractingUpdate() {}

  /// Extraction has no separate `Updates.State` bucket -- state stays
  /// `.downloading` with whatever progress download already left in
  /// place; this callback's own `progress` argument is never used.
  func showExtractionReceivedProgress(_ progress: Double) {}

  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    pendingInstallReply = reply
    setState(.downloaded)
  }

  func showInstallingUpdate(
    withApplicationTerminated applicationTerminated: Bool,
    retryTerminatingApplication: @escaping () -> Void
  ) {}

  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }

  func showUpdateInFocus() {}

  func dismissUpdateInstallation() {
    pendingUpdateReply = nil
    pendingInstallReply = nil
  }
}

extension SparkleUpdaterAdapter {
  fileprivate func setExpectedContentLength(_ length: UInt64) {
    expectedContentLength = length
    receivedContentLength = 0
  }

  fileprivate func accumulateReceivedContentLength(_ length: UInt64) {
    receivedContentLength += length

    guard expectedContentLength > 0 else {
      setState(.downloading(progress: nil))

      return
    }

    let progress = Int(
      (Double(receivedContentLength) / Double(expectedContentLength) * 100).rounded())

    setState(.downloading(progress: min(progress, 100)))
  }

  fileprivate func recordFailure(_ error: Error) {
    let nsError = error as NSError
    let code = OSStatus(nsError.code)

    // Two SUError codes are routine outcomes, not failures.
    if code == SUError.noUpdateError.rawValue {
      setState(.idle)

      return
    }

    if code == SUError.installationCanceledError.rawValue {
      setState(.updateCancelled)

      return
    }

    let (phase, failureMode) = mapSparkleError(code)

    applyFailure(phase: phase, failureMode: failureMode, errorCode: sparkleErrorCaseName(code))
  }

  /// Shared tail end of classifying any Sparkle failure, regardless of
  /// which callback surfaced it -- builds the failure, buffers it, and
  /// transitions `state`.
  fileprivate func applyFailure(
    phase: Updates.Phase, failureMode: Updates.FailureMode, errorCode: String
  ) {
    let (failure, failedState) = buildFailureState(
      platform: "sparkle", failureMode: failureMode, phase: phase, errorCode: errorCode)

    lastError = failure
    let knownTarget = targetVersion

    Task {
      if let knownTarget { await bufferedFactsStore.recordTargetVersion(knownTarget) }

      await bufferedFactsStore.recordUpdateError(failure)
    }

    setState(failedState)
    for listener in onUpdateErrorListeners { listener(failure) }
  }
}
