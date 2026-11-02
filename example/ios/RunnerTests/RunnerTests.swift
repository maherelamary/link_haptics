import Flutter
import XCTest

@testable import link_haptics

/// Checks what the plugin answers over its method channel.
///
/// None of these can tell whether a haptic was felt. They need no haptic
/// hardware either, so a simulator is enough to run them.
class RunnerTests: XCTestCase {

  private let plugin = LinkHapticsPlugin()

  func testAnUnknownMethodIsNotImplemented() {
    XCTAssertIdentical(
      answer(to: "getPlatformVersion") as? NSObject,
      FlutterMethodNotImplemented
    )
  }

  func testSupportAnswersInTheWordsDartReads() throws {
    let support = try XCTUnwrap(answer(to: "support") as? [String: Any])
    let fidelity = try XCTUnwrap(support["fidelity"] as? String)

    XCTAssertTrue(["none", "intensity", "full"].contains(fidelity), fidelity)
    XCTAssertNotNil(support["continuous"] as? Bool)
  }

  func testAPatternWithNoEventsSaysWhyItDidNotPlay() throws {
    let play = try XCTUnwrap(
      answer(to: "play", ["events": [[String: Any]]()]) as? [String: Any]
    )

    XCTAssertEqual(play["played"] as? Bool, false)
    XCTAssertEqual(play["reason"] as? String, "no events in the pattern")
  }

  func testARegistrationReplaysUntilItIsReleased() throws {
    let support = answer(to: "support") as? [String: Any]
    try XCTSkipIf(support?["fidelity"] as? String == "none", "no haptics here")

    let tap: [String: Any] = [
      "type": "transient", "delayMs": 0, "intensity": 1.0, "sharpness": 0.5,
    ]
    let id = try XCTUnwrap(answer(to: "register", ["events": [tap]]) as? Int)

    let replay = answer(to: "playRegistered", ["id": id]) as? [String: Any]
    XCTAssertEqual(replay?["played"] as? Bool, true)

    _ = answer(to: "unregister", ["id": id])

    let late = answer(to: "playRegistered", ["id": id]) as? [String: Any]
    XCTAssertEqual(late?["played"] as? Bool, false)
    XCTAssertEqual(late?["registrationLost"] as? Bool, true)
  }

  /// Sends one call the way the channel does and returns what came back.
  private func answer(to method: String, _ arguments: Any? = nil) -> Any? {
    var answer: Any?
    let answered = expectation(description: "\(method) answers")
    plugin.handle(FlutterMethodCall(methodName: method, arguments: arguments)) {
      answer = $0
      answered.fulfill()
    }
    wait(for: [answered], timeout: 1)
    return answer
  }
}
