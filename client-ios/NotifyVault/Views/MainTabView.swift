import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var store: VaultStore
    @State private var selectedTab: Tab = .messages

    enum Tab: Hashable {
        case messages
        case actions
        case ingest
        case digest
        case settings
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            ConversationListView()
                .tabItem {
                    Label("消息", systemImage: selectedTab == .messages ? "message.fill" : "message")
                }
                .badge(store.unreadBadgeCount)
                .tag(Tab.messages)

            ActionHubView()
                .tabItem {
                    Label("待办", systemImage: selectedTab == .actions ? "checklist.checked" : "checklist")
                }
                .badge(store.pendingTodoBadgeCount)
                .tag(Tab.actions)

            ManualIngestView()
                .tabItem {
                    Label("录入", systemImage: selectedTab == .ingest ? "plus.circle.fill" : "plus.circle")
                }
                .tag(Tab.ingest)

            DigestView()
                .tabItem {
                    Label("汇总", systemImage: selectedTab == .digest ? "doc.text.fill" : "doc.text")
                }
                .tag(Tab.digest)

            SettingsView()
                .tabItem {
                    Label("我的", systemImage: selectedTab == .settings ? "person.fill" : "person")
                }
                .tag(Tab.settings)
        }
        .tint(VaultTheme.green)
    }
}
