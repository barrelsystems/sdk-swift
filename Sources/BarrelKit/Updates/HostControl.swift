import Foundation

struct HostControlParams: Sendable {
  var adapter: SparkleUpdaterAdapter
  /// Called with the version about to be applied, immediately before every
  /// `quitAndInstall()` call -- the version-expectation marker a later
  /// startup compares against to confirm the apply actually landed.
  var recordVersionExpectation: @Sendable (String) async -> Void
  /// Called when this session's own apply attempt already failed and was
  /// classified -- clears the marker above so the next startup doesn't
  /// also report it as an unexplained mismatch.
  var clearVersionExpectation: @Sendable () async -> Void
  /// Reply to an already-deferred application quit when no verified download is ready.
  var completeDeferredTermination: @Sendable @MainActor () -> Void
  /// Await after marking applying and before the native relaunch can
  /// terminate the process. Network failure remains fail-open.
  var syncApplyingState: @Sendable () async -> Void
}

/// Records applying before handing control to the native installer.
@MainActor
final class HostControl {
  private let params: HostControlParams
  // Set right before quitAndInstall(), so a `.failed` transition that
  // follows it synchronously is known to be this same apply attempt.
  private var awaitingApplyOutcome = false
  private var stateChange: Task<Void, Never>?

  init(params: HostControlParams) {
    self.params = params

    params.adapter.onStateChange { [weak self] state in
      self?.stateChange = Task { await self?.handleStateChange(state) }
    }
  }

  func settled() async { await stateChange?.value }

  /// Starts a native download without a backend authorization request.
  private func attemptDownload() async -> Bool {
    params.adapter.downloadUpdate()

    return true
  }

  private func handleStateChange(_ state: Updates.State) async {
    if case .failed = state, awaitingApplyOutcome {
      awaitingApplyOutcome = false
      await params.clearVersionExpectation()
    }
  }

  /// Starts a download only when the native updater reports one available.
  func downloadUpdate() async -> Bool {
    guard case .available = params.adapter.getUpdateState() else { return false }

    return await attemptDownload()
  }

  /// Manual apply requires a verified native download.
  func applyUpdate() async -> Bool {
    guard case .downloaded = params.adapter.getUpdateState() else { return false }

    await proceedWithApply()

    return true
  }

  /// An unavailable install must complete the application termination that was already deferred.
  func applyUpdateForTermination() async {
    guard case .downloaded = params.adapter.getUpdateState() else {
      params.completeDeferredTermination()

      return
    }

    await proceedWithApply()
  }

  // Native installation owns relaunch; an unavailable update needs an explicit reply to the application
  // termination deferral.
  private func proceedWithApply() async {
    if let version = params.adapter.getTargetVersion() {
      await params.recordVersionExpectation(version)
      awaitingApplyOutcome = true
    }

    params.adapter.markApplying()
    await params.syncApplyingState()
    params.adapter.quitAndInstall()
  }
}
