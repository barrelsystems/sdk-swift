import Foundation

/// Shared SDK connection settings and configuration for enabled update behavior.
public struct InitConfig: Sendable {
  public var projectToken: String
  /// Advanced reporting endpoint override. Omit to use Barrel Cloud.
  public var baseURL: String?
  public var debug: Bool
  public var updates: Updates.Config

  public init(
    projectToken: String, baseURL: String? = nil, debug: Bool = false,
    updates: Updates.Config = .init()
  ) {
    self.projectToken = projectToken
    self.baseURL = baseURL
    self.debug = debug
    self.updates = updates
  }
}
