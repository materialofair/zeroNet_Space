//
//  LoginView.swift
//  ZeroNet-Space
//
//  登录界面
//  验证用户密码
//

import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var viewModel: AuthenticationViewModel
    @FocusState private var isPasswordFocused: Bool

    var body: some View {
        VaultAuthenticationScreen(setup: false, submit: unlock) {
            VaultPasswordField(placeholder: String(localized: "login.passwordPlaceholder"),
                               text: $viewModel.password, setup: false)
                .focused($isPasswordFocused)
                .submitLabel(.go)
                .onSubmit(unlock)
        }
        .loadingOverlay(
            isShowing: viewModel.isProcessing,
            message: String(localized: "login.verifying")
        )
    }

    private func unlock() {
        guard viewModel.isLoginButtonEnabled else { return }
        isPasswordFocused = false
        viewModel.login()
    }
}

// MARK: - Shared authentication controls

struct VaultPasswordField: View {
    @EnvironmentObject private var viewModel: AuthenticationViewModel
    let placeholder: String
    @Binding var text: String
    let setup: Bool
    var confirming = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: confirming ? "lock.rotation" : "lock")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Group {
                if viewModel.showPassword {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textContentType(setup ? .newPassword : .password)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .modifier(VaultPrivateInput())
            .privacySensitive()
            .frame(minHeight: 48)

            if !confirming {
                Button(action: viewModel.togglePasswordVisibility) {
                    Image(systemName: viewModel.showPassword ? "eye.slash" : "eye")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: viewModel.showPassword
                                           ? "setup.hidePassword" : "setup.showPassword"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, confirming ? 14 : 4)
        .padding(.vertical, 2)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(viewModel.errorMessage == nil ? Color(.separator) : .red, lineWidth: 1)
        }
    }
}

struct VaultAuthenticationScreen<Fields: View>: View {
    @EnvironmentObject private var viewModel: AuthenticationViewModel
    @Environment(\.scenePhase) private var phase
    let setup: Bool
    let submit: () -> Void
    @ViewBuilder let fields: Fields

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 18) {
                        header(compact: geometry.size.height < 620)
                        VStack(alignment: .leading, spacing: 10) {
                            fields
                            if let error = viewModel.errorMessage {
                                Label(error, systemImage: "exclamationmark.circle.fill")
                                    .foregroundStyle(.red)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .disabled(viewModel.isProcessing)
                        if setup { warning }
                        submitButton
                        if !setup, viewModel.offersBiometricUnlock {
                            Button {
                                viewModel.unlockWithBiometrics()
                            } label: {
                                Label(String(localized: "bio.unlock"), systemImage: "person.badge.key")
                                    .font(.body.weight(.medium)).frame(minHeight: 44)
                            }
                            .disabled(viewModel.isProcessing)
                            .accessibilityIdentifier("bio.unlock")
                        }
                        if !setup { warning }
                        Text(String(localized: "privacy.offline"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.center)
                        PrivacyPolicyLink()
                            .font(.footnote)
                            .disabled(viewModel.isProcessing)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 500, minHeight: geometry.size.height)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .clipped()
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(.vaultAccent)
        .onChange(of: phase) { _, phase in
            if phase != .active { viewModel.showPassword = false }
        }
        .onDisappear { viewModel.showPassword = false }
    }

    private func header(compact: Bool) -> some View {
        VStack(spacing: 6) {
            Image("AppIconDisplay")
                .resizable()
                .scaledToFit()
                .frame(width: compact ? 42 : 64, height: compact ? 42 : 64)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : 15, style: .continuous))
                .accessibilityHidden(true)
            Text(String(localized: setup ? "setup.header.title" : "login.title"))
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(String(localized: setup ? "setup.header.subtitle" : "login.subtitle"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var warning: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "key")
                .foregroundStyle(Color.vaultAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: setup ? "setup.requirement.important" : "login.forgotPassword"))
                    .font(.subheadline.weight(.semibold))
                Text(String(localized: "auth.vaultWarning"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vaultAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var submitButton: some View {
        Button(action: submit) {
            Group {
                if viewModel.isProcessing {
                    ProgressView()
                } else {
                    Text(String(localized: setup ? "setup.finish" : "login.unlock"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(setup ? !viewModel.isSetupButtonEnabled : !viewModel.isLoginButtonEnabled)
    }
}

// MARK: - Preview

#Preview {
    LoginView()
}
