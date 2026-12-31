import SwiftUI

// F50 - the app's tab bar: Rooms and Usage, for the Setup role only (C1).

/// Which tab shows, shared with Rooms, whose cameras stop and whose page holds still behind Usage.
@Observable
final class HomeTabs {
    enum Tab { case rooms, usage }

    var selected = Tab.rooms {
        didSet { if selected == .usage { hasOpenedUsage = true } }
    }
    /// Usage does nothing before it's first shown (C3).
    private(set) var hasOpenedUsage = false
    /// Rooms' own bar is at the bottom then.
    var isArranging = false
}

/// The whole home: with tabs, or only Rooms for the other roles.
struct HomeTabsView: View {
    let source: RoomsScreen.Source

    @State private var tabs = HomeTabs()

    var body: some View {
        if HomeUsageAccess.isShown() {
            TabView(selection: $tabs.selected) {
                Tab("Rooms", systemImage: "house", value: HomeTabs.Tab.rooms) {
                    NavigationStack { RoomsScreen(source: source, tabs: tabs) }
                        .toolbarVisibility(tabs.isArranging ? .hidden : .automatic, for: .tabBar)
                }
                Tab("Usage", systemImage: "chart.bar", value: HomeTabs.Tab.usage) {
                    if tabs.hasOpenedUsage { NavigationStack { HomeUsageView(source: source, tabs: tabs) } }
                }
            }
        } else {
            NavigationStack { RoomsScreen(source: source) }
        }
    }
}
