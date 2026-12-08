import XCTest
@testable import Lada

final class ActivityFilterTests: XCTestCase {
    func testCategoriesMatchExactly() {
        XCTAssertTrue(ActivityView.matches(category: "Container Machines", filter: "Container Machines"))
        XCTAssertFalse(ActivityView.matches(category: "Virtual Machines", filter: "Container Machines"))
        XCTAssertTrue(ActivityView.matches(category: "Virtual Machines", filter: "Virtual Machines"))
        XCTAssertFalse(ActivityView.matches(category: "Container Machines", filter: "Virtual Machines"))
        XCTAssertTrue(ActivityView.matches(category: "images", filter: "Images"))
        XCTAssertFalse(ActivityView.matches(category: "Image", filter: "Images"))
    }

    func testAllShowsEverything() {
        for category in ["Runtime", "Virtual Machines", "Container Machines", "Machines", "Stacks"] {
            XCTAssertTrue(ActivityView.matches(category: category, filter: ActivityView.allFilter))
        }
    }

    func testEventsLoggedAsMachinesShowUnderContainerMachines() {
        XCTAssertTrue(ActivityView.matches(category: "Machines", filter: "Container Machines"))
        XCTAssertFalse(ActivityView.matches(category: "Machines", filter: "Virtual Machines"))
    }
}
