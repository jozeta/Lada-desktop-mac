import Foundation

/// One heading of the main window's sidebar and the pages under it.
public struct SidebarGroup: Equatable, Sendable {
    public var title: String
    public var sections: [NavigationSection]
    /// The heading is a button that folds its pages away.
    public var collapsible: Bool
}

/// Which pages the sidebar shows, in which groups and order. Every `NavigationSection` appears
/// exactly once; the view only draws what this says.
public enum SidebarLayout {
    public static let library = SidebarGroup(title: "Library", sections: [.imageLibrary, .stacks, .vmLibrary], collapsible: true)

    public static let groups: [SidebarGroup] = [
        SidebarGroup(title: "Containers", sections: [.overview, .containers, .images, .dockerfileEditor], collapsible: false),
        SidebarGroup(title: "Virtual Machines", sections: [.vmOverview, .virtualMachines], collapsible: false),
        SidebarGroup(title: "Infrastructure",
                     sections: [.networks, .volumes, .machines, .nodeGraph, .registries], collapsible: false),
        library,
        SidebarGroup(title: "System", sections: [.activity, .settings], collapsible: false)
    ]

    /// The pages drawn under a group: none while a collapsible group is folded.
    public static func visibleSections(of group: SidebarGroup, collapsed: Bool) -> [NavigationSection] {
        group.collapsible && collapsed ? [] : group.sections
    }

    /// A folded group holding the selected page shows the selected style on its heading, so it's
    /// clear where the open page lives.
    public static func headerShowsSelection(_ group: SidebarGroup, collapsed: Bool, selected: NavigationSection) -> Bool {
        group.collapsible && collapsed && group.sections.contains(selected)
    }

    public static func headerAccessibilityLabel(_ group: SidebarGroup, collapsed: Bool) -> String {
        "\(group.title), \(collapsed ? "collapsed" : "expanded")"
    }
}
