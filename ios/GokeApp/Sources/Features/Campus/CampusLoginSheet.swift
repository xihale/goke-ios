import Foundation
import GokeShared
import SwiftUI

// MARK: - CampusLoginSheet

struct CampusLoginSheet: View {
    struct ConfirmAlert: Sendable {
        let title: String
        let message: String
        let confirmLabel: String
    }

    private let navigationTitle: String
    private let footerText: String
    private let successToast: String
    private let confirmAlert: ConfirmAlert?
    private let loadCredentials: @MainActor () async -> (account: String?, password: String?)
    private let authenticate: @MainActor (String, String) async throws -> Void
    private let onSuccess: @MainActor () -> Void

    @Environment(ActionDispatcher.self) private var actions
    @Environment(\.gokeTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var account: String = ""
    @State private var password: String = ""
    @State private var isSubmitting: Bool = false
    @State private var showSubmitConfirm: Bool = false
    @State private var errorText: String?

    init(
        navigationTitle: String,
        footerText: String,
        successToast: String,
        confirmAlert: ConfirmAlert? = nil,
        loadCredentials: @escaping @MainActor () async -> (account: String?, password: String?),
        authenticate: @escaping @MainActor (String, String) async throws -> Void,
        onSuccess: @escaping @MainActor () -> Void
    ) {
        self.navigationTitle = navigationTitle
        self.footerText = footerText
        self.successToast = successToast
        self.confirmAlert = confirmAlert
        self.loadCredentials = loadCredentials
        self.authenticate = authenticate
        self.onSuccess = onSuccess
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("学号") {
                        TextField("统一身份认证学号", text: $account)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .textContentType(.username)
                    }
                    LabeledContent("密码") {
                        SecureField("统一身份认证密码", text: $password)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.password)
                    }
                } header: {
                    Text("统一身份认证登录")
                } footer: {
                    Text(footerText)
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.subheadline)
                            .foregroundStyle(theme.error)
                    }
                }

                Section {
                    Button {
                        if confirmAlert != nil {
                            showSubmitConfirm = true
                        } else {
                            Task { await submitLogin() }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView().controlSize(.small)
                            }
                            Text(isSubmitting ? "登录中…" : "登录")
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                    }
                    .disabled(
                        isSubmitting
                            || account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || password.isEmpty
                    )
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .gokeKeyboardDoneToolbar()
            .navigationTitle(navigationTitle)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .alert(
                confirmAlert?.title ?? "",
                isPresented: $showSubmitConfirm,
                presenting: confirmAlert
            ) { alert in
                Button(alert.confirmLabel) {
                    Task { await submitLogin() }
                }
                Button("取消", role: .cancel) {}
            } message: { alert in
                Text(alert.message)
            }
            .task {
                let creds = await loadCredentials()
                if account.isEmpty, let savedAccount = creds.account {
                    account = savedAccount
                }
                if password.isEmpty, let savedPassword = creds.password {
                    password = savedPassword
                }
            }
        }
    }

    private func submitLogin() async {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty, !password.isEmpty else { return }
        isSubmitting = true
        errorText = nil
        defer { isSubmitting = false }
        do {
            try await authenticate(trimmedAccount, password)
            actions.showToast(message: successToast)
            onSuccess()
            dismiss()
        } catch {
            errorText = CampusHelpers.campusErrorMessage(error)
        }
    }
}
