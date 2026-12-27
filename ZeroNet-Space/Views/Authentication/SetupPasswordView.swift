//
//  SetupPasswordView.swift
//  ZeroNet-Space
//
//  首次设置密码界面
//  引导用户创建应用密码
//

import SwiftUI

struct SetupPasswordView: View {
    @EnvironmentObject private var viewModel: AuthenticationViewModel
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case password
        case confirmPassword
    }

    var body: some View {
        VaultAuthenticationScreen(setup: true, submit: finish) {
            Text(String(format: String(localized: "auth.passwordRange"),
                        AppConstants.minPasswordLength, AppConstants.maxPasswordLength))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VaultPasswordField(placeholder: String(localized: "setup.passwordPlaceholder"),
                               text: $viewModel.password, setup: true)
                .focused($focusedField, equals: .password)
                .submitLabel(.next)
                .onSubmit { focusedField = .confirmPassword }

            if !viewModel.password.isEmpty {
                HStack {
                    Text(String(localized: "setup.passwordStrength"))
                        .foregroundStyle(.secondary)
                    Text(viewModel.passwordStrength.text)
                        .fontWeight(.semibold)
                        .foregroundStyle(viewModel.passwordStrength.color)
                }
                .font(.footnote)
            }

            VaultPasswordField(placeholder: String(localized: "setup.confirmPasswordPlaceholder"),
                               text: $viewModel.confirmPassword, setup: true, confirming: true)
                .focused($focusedField, equals: .confirmPassword)
                .submitLabel(.done)
                .onSubmit(finish)

            if !viewModel.confirmPassword.isEmpty && viewModel.errorMessage == nil {
                let matches = viewModel.password == viewModel.confirmPassword
                Label(String(localized: matches ? "setup.passwordMatch" : "setup.passwordMismatch"),
                      systemImage: matches ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(matches ? Color.vaultAccent : .red)
            }
        }
        .onChange(of: viewModel.password) { _, _ in viewModel.errorMessage = nil }
        .onChange(of: viewModel.confirmPassword) { _, _ in viewModel.errorMessage = nil }
    }

    private func finish() {
        guard viewModel.isSetupButtonEnabled else { return }
        focusedField = nil
        viewModel.setupPassword()
    }
}

// MARK: - Preview

#Preview {
    SetupPasswordView()
}
