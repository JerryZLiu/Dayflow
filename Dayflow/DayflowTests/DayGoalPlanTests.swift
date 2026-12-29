import XCTest

@testable import Dayflow

final class DayGoalPlanTests: XCTestCase {
  func testClickingAnUntrackedCategoryStartsWithFocus() {
    XCTAssertEqual(DayGoalCategoryKind.clickTarget(lastRemovedFrom: nil), .focus)
  }

  func testClickingAfterRemovalMovesOnToTheOtherPanel() {
    XCTAssertEqual(DayGoalCategoryKind.clickTarget(lastRemovedFrom: .focus), .distraction)
    XCTAssertEqual(DayGoalCategoryKind.clickTarget(lastRemovedFrom: .distraction), .focus)
  }
}
