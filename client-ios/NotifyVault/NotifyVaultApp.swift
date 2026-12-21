import SwiftUI

@main
struct NotifyVaultApp: App {
    @StateObject private var store = VaultStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(store)
                .tint(VaultTheme.green)
                .task {
                    VaultNotificationManager.shared.configureAndRequestAuthorization()
                    await store.boot()
                    VaultNotificationManager.shared.updateBadgeCount(store.unreadBadgeCount)
                    if store.isAuthenticated && store.isLocked {
                        await store.unlockWithBiometrics()
                    }
                }
                .onChange(of: store.unreadBadgeCount) { _, newCount in
                    VaultNotificationManager.shared.updateBadgeCount(newCount)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    store.handleScenePhase(newPhase)
                    if newPhase == .active && store.isAuthenticated && store.isLocked {
                        Task { await store.unlockWithBiometrics() }
                    }
                }
        }
    }
}

private struct RootContainerView: View {
    @EnvironmentObject private var store: VaultStore

    var body: some View {
        ZStack {
            if store.isBooting {
                SplashLoadingView()
            } else if store.isAuthenticated {
                MainTabView()
            } else {
                LoginView()
            }

            if store.isAuthenticated && store.isLocked {
                BiometricLockOverlay()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.isAuthenticated)
        .animation(.easeInOut(duration: 0.2), value: store.isLocked)
    }
}

private struct SplashLoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(VaultTheme.green)
                .frame(width: 68, height: 68)
                .overlay(
                    Text("V")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
                .shadow(color: VaultTheme.green.opacity(0.28), radius: 12, y: 5)

            Text("关键信息库")
                .font(.title3.weight(.semibold))
            ProgressView()
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct BiometricLockOverlay: View {
    @EnvironmentObject private var store: VaultStore
    private let bioType = BiometricAuth.currentBiometricType()

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(VaultTheme.green)
                    .frame(width: 64, height: 64)
                    .overlay(
                        Image(systemName: bioType.systemImage)
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(.white)
                    )

                VStack(spacing: 6) {
                    Text("关键信息库已锁定")
                        .font(.headline)
                    Text("使用 \(bioType.displayName) 解锁查看私人归档")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await store.unlockWithBiometrics() }
                } label: {
                    Label("使用 \(bioType.displayName) 解锁", systemImage: bioType.systemImage)
                        .font(.headline)
                        .frame(maxWidth: 240)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(VaultTheme.green)
            }
            .padding(32)
        }
    }
}
