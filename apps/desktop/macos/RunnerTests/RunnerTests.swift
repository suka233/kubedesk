import FlutterMacOS
import ServiceManagement
import XCTest
@testable import KubeDesk_Dev

class RunnerTests: XCTestCase {

  func testClosingTheLastWindowAutomaticallyDoesNotRequestQuit() {
    XCTAssertFalse(WindowManager.shouldQuitAfterClosingWindow(
      userInitiated: false, keepInTray: false, hasOtherOpenWindow: false))
  }

  func testClosingTheLastWindowManuallyRequestsQuitUnlessKeptInTray() {
    XCTAssertTrue(WindowManager.shouldQuitAfterClosingWindow(
      userInitiated: true, keepInTray: false, hasOtherOpenWindow: false))
    XCTAssertFalse(WindowManager.shouldQuitAfterClosingWindow(
      userInitiated: true, keepInTray: true, hasOtherOpenWindow: false))
  }

  func testClosingOneOfSeveralWindowsManuallyDoesNotRequestQuit() {
    XCTAssertFalse(WindowManager.shouldQuitAfterClosingWindow(
      userInitiated: true, keepInTray: false, hasOtherOpenWindow: true))
  }

  @available(macOS 13.0, *)
  func testRegistersWhenServiceIsNotFoundOrNotRegistered() throws {
    for initial in [SMAppService.Status.notFound, .notRegistered] {
      var current = initial
      let status = try DesktopMaintenancePlugin.registerService(status: { current }) {
        current = .enabled
      }
      XCTAssertEqual(status, .enabled)
    }
  }

  @available(macOS 13.0, *)
  func testSkipsRegistrationWhenEnabledOrAwaitingApproval() throws {
    for current in [SMAppService.Status.enabled, .requiresApproval] {
      let status = try DesktopMaintenancePlugin.registerService(status: { current }) {
        XCTFail("The service is already registered")
      }
      XCTAssertEqual(status, current)
    }
  }

  @available(macOS 13.0, *)
  func testUsesRegisteredStatusEvenIfRegisterThrows() throws {
    for registered in [SMAppService.Status.requiresApproval, .enabled] {
      var current = SMAppService.Status.notFound
      let status = try DesktopMaintenancePlugin.registerService(status: { current }) {
        current = registered
        throw NSError(domain: "ExampleService", code: 1)
      }
      XCTAssertEqual(status, registered)
    }
  }

  @available(macOS 13.0, *)
  func testReturnsOriginalRegistrationErrorWhenServiceIsStillNotFound() {
    let error = NSError(domain: "ExampleService", code: 42, userInfo: [
      NSLocalizedDescriptionKey: "The service could not register",
    ])
    XCTAssertThrowsError(try DesktopMaintenancePlugin.registerService(status: { .notFound }) {
      throw error
    }) { failure in
      let response = DesktopMaintenancePlugin.agentError(failure)
      let details = response.details as? [String: Any]
      XCTAssertEqual(response.message, error.localizedDescription)
      XCTAssertEqual(details?["domain"] as? String, error.domain)
      XCTAssertEqual(details?["code"] as? Int, error.code)
    }
  }
}
