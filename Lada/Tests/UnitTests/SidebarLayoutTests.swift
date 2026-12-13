import XCTest
@testable import Lada

/// The sidebar's groups, the collapsible Library group, and the VM Library page in navigation.
@MainActor
final class SidebarLayoutTests: XCTestCase {
    func testEveryPageAppearsExactlyOnce() {
        let listed = SidebarLayout.groups.flatMap(\.sections)
        XCTAssertEqual(listed.count, Set(listed).count, "no page is listed twice")
        XCTAssertEqual(Set(listed), Set(NavigationSection.allCases))
    }

    func testGroupsAndOrder() {
        XCTAssertEqual(SidebarLayout.groups.map(\.title), ["Containers", "Virtual Machines", "Infrastructure", "Library", "System"])
        XCTAssertEqual(SidebarLayout.groups[0].sections, [.overview, .containers, .images, .dockerfileEditor])
        XCTAssertEqual(SidebarLayout.groups[1].sections, [.vmOverview, .virtualMachines])
        XCTAssertEqual(SidebarLayout.groups[2].sections, [.networks, .volumes, .machines, .nodeGraph, .registries])
        XCTAssertEqual(SidebarLayout.groups[3].sections, [.imageLibrary, .stacks, .vmLibrary])
        XCTAssertEqual(SidebarLayout.groups[4].sections, [.activity, .settings])
        XCTAssertEqual(SidebarLayout.groups.filter(\.collapsible).map(\.title), ["Library"])
    }

    func testCollapsedLibraryHidesItsRowsAndMarksTheHeaderWhenItHoldsTheSelection() {
        let library = SidebarLayout.library
        XCTAssertEqual(SidebarLayout.visibleSections(of: library, collapsed: false), [.imageLibrary, .stacks, .vmLibrary])
        XCTAssertEqual(SidebarLayout.visibleSections(of: library, collapsed: true), [])
        XCTAssertTrue(SidebarLayout.headerShowsSelection(library, collapsed: true, selected: .vmLibrary))
        XCTAssertFalse(SidebarLayout.headerShowsSelection(library, collapsed: false, selected: .vmLibrary))
        XCTAssertFalse(SidebarLayout.headerShowsSelection(library, collapsed: true, selected: .containers))
        // Groups that can't collapse always show their rows.
        XCTAssertEqual(SidebarLayout.visibleSections(of: SidebarLayout.groups[0], collapsed: true).count, 4)
        XCTAssertEqual(SidebarLayout.headerAccessibilityLabel(library, collapsed: true), "Library, collapsed")
        XCTAssertEqual(SidebarLayout.headerAccessibilityLabel(library, collapsed: false), "Library, expanded")
    }

    func testCollapseStateRoundTripsThroughPreferences() {
        let defaults = UserDefaults.standard
        let key = "lada.sidebar.libraryCollapsed"
        let saved = defaults.object(forKey: key)
        defer {
            if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        XCTAssertFalse(AppPreferences().sidebarLibraryCollapsed, "expanded by default")
        AppPreferences().sidebarLibraryCollapsed = true
        XCTAssertTrue(AppPreferences().sidebarLibraryCollapsed)
        AppPreferences().sidebarLibraryCollapsed = false
        XCTAssertFalse(AppPreferences().sidebarLibraryCollapsed)
    }

    func testVMLibraryIsAPageEverywhere() {
        XCTAssertEqual(NavigationSection.vmLibrary.rawValue, "VM Library")
        let titles = CommandPalette.items(query: "VM Lib", inputs: UniversalSearch.Inputs(), context: PaletteContext()).map(\.title)
        XCTAssertTrue(titles.contains("VM Library"), "\(titles)")
        let preferences = AppPreferences()
        let saved = preferences.defaultLandingSectionRaw
        defer { preferences.defaultLandingSectionRaw = saved }
        preferences.defaultLandingSection = .vmLibrary
        XCTAssertEqual(preferences.defaultLandingSection, .vmLibrary)
        XCTAssertEqual(AccessibilityID.sidebarRow(.vmLibrary), "lada.sidebar.vmLibrary")
        XCTAssertEqual(AccessibilityID.sidebarLibraryGroup, "lada.sidebar.group.library")
    }

    func testVMOverviewIsAPageEverywhere() {
        XCTAssertEqual(NavigationSection.vmOverview.rawValue, "VM Overview")
        XCTAssertEqual(NavigationSection(storedValue: "VM Overview"), .vmOverview)
        let titles = CommandPalette.items(query: "VM Over", inputs: UniversalSearch.Inputs(), context: PaletteContext()).map(\.title)
        XCTAssertTrue(titles.contains("VM Overview"), "\(titles)")
        let preferences = AppPreferences()
        let saved = preferences.defaultLandingSectionRaw
        defer { preferences.defaultLandingSectionRaw = saved }
        preferences.defaultLandingSection = .vmOverview
        XCTAssertEqual(preferences.defaultLandingSection, .vmOverview)
        XCTAssertEqual(AccessibilityID.sidebarRow(.vmOverview), "lada.sidebar.vmOverview")
    }
}
