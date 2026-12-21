import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var store: VaultStore

    @State private var serverURL: String = VaultCredentialsStore.shared.serverURL
    @State private var username: String = VaultCredentialsStore.shared.username
    @State private var password: String = VaultCredentialsStore.shared.password ?? ""
    @State private var rememberPassword: Bool = VaultCredentialsStore.shared.rememberPassword

    @State private var isSubmitting = false
    @State private var isTestingServer = false
    @State private var testStatusMessage: String?
    @State private var testStatusIsOK = false
    @State private var errorMessage: String?

    @FocusState private var focusedField: Field?

    private enum Field {
        case server, username, password
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    headerSection
                    formCard
                    loginButton
                    securityFootnote
                }
                .padding(.horizontal, 22)
                .padding(.top, 36)
                .padding(.bottom, 32)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var headerSection: some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(VaultTheme.green)
                .frame(width: 66, height: 66)
                .overlay(
                    Text("V")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
                .shadow(color: VaultTheme.green.opacity(0.26), radius: 10, y: 4)

            Text("关键信息库")
                .font(.title2.weight(.bold))

            Text("scrypt 单向不可逆加密 · 严格只读归档")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var formCard: some View {
        VStack(spacing: 0) {
            // Server URL
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("服务器地址", systemImage: "server.rack")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task { await testConnection() }
                    } label: {
                        if isTestingServer {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Text("测试连接")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(VaultTheme.green)
                        }
                    }
                    .disabled(serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTestingServer)
                }

                TextField("https://vault.example.com 或 http://192.168.x.x:8000", text: $serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .server)
                    .onSubmit { focusedField = .username }

                if let testStatusMessage {
                    Text(testStatusMessage)
                        .font(.caption2)
                        .foregroundStyle(testStatusIsOK ? VaultTheme.green : VaultTheme.danger)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider().padding(.leading, 16)

            // Username
            HStack(spacing: 12) {
                Image(systemName: "person")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                TextField("账号", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().padding(.leading, 16)

            // Password
            HStack(spacing: 12) {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .password)
                    .onSubmit { Task { await submitLogin() } }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().padding(.leading, 16)

            // Remember password
            Toggle(isOn: $rememberPassword) {
                Text("通过 Keychain 记住密码并自动登录")
                    .font(.subheadline)
            }
            .tint(VaultTheme.green)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var loginButton: some View {
        VStack(spacing: 10) {
            Button {
                Task { await submitLogin() }
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(isSubmitting ? "正在登录..." : "登录")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .tint(VaultTheme.green)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .disabled(isSubmitting || serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || username.isEmpty || password.isEmpty)

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(VaultTheme.danger)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var securityFootnote: some View {
        VStack(spacing: 4) {
            Text("仅支持单向归档与只读查询，不会发送任何外部消息。")
            Text("登录凭证保存在本机 iOS 钥匙串（Keychain）中。")
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .multilineTextAlignment(.center)
        .padding(.top, 8)
    }

    private func testConnection() async {
        isTestingServer = true
        testStatusMessage = nil
        defer { isTestingServer = false }
        do {
            let health = try await store.testServerConnection(serverURL)
            testStatusIsOK = true
            let modelText = health.model.map { " · 模型 \($0)" } ?? ""
            testStatusMessage = "连接正常（\(health.status)\(modelText)）"
        } catch {
            testStatusIsOK = false
            testStatusMessage = error.localizedDescription
        }
    }

    private func submitLogin() async {
        focusedField = nil
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await store.login(
                rawServerURL: serverURL,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                rememberPassword: rememberPassword
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
