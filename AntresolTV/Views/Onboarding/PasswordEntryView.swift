import AntresolKit
import SwiftUI

/// Password prompt for a protected profile. For a Family, the password is its own («Семья»'s
/// password) or, with `member`, that member's.
struct PasswordEntryView: View {
    let profile: Profile
    /// A Family signed in with this member's password.
    var member: FamilySignInMember?
    /// The way back: «Cancel» from the picker, «Back» from a QR (`ConfirmProfileView`).
    var cancelTitle: LocalizedStringKey = "Cancel"
    let onCancel: () -> Void

    @Environment(AppState.self) private var appState
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(spacing: 44) {
            if let member {
                AvatarView(name: member.name, preset: member.avatarPreset, photo: member.photo, size: 200)
            } else {
                AvatarView(profile: profile, size: 200)
            }
            Text(verbatim: title)
                .font(Theme.Typography.pageTitle)
                .foregroundStyle(Theme.Colors.label)
                .multilineTextAlignment(.center)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($isFieldFocused)
                .submitLabel(.go)
                .onSubmit(signIn)
                .disabled(isSigningIn)
                .frame(width: 760)

            Group {
                if isSigningIn {
                    ProgressView()
                } else if let errorMessage {
                    ErrorLine(message: errorMessage)
                }
            }
            .frame(minHeight: 44)

            HStack(spacing: 28) {
                Button(action: signIn) {
                    Label("Sign In", systemImage: "arrow.right")
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .disabled(password.isEmpty || isSigningIn)

                Button(cancelTitle, action: onCancel)
                    .buttonStyle(PillButtonStyle(kind: .glass))
            }
            .focusSection()
        }
        .padding(.horizontal, Theme.Layout.margin)
        .onAppear { isFieldFocused = true }
        .onExitCommand(perform: onCancel)
    }

    /// The member's name; a Family's own: «Пароль «Семья»»; otherwise the profile's name.
    private var title: String {
        if let member { return member.name }
        if profile.isFamily { return String(localized: "\(profile.name)'s password", bundle: .localized) }
        return profile.name
    }

    private func signIn() {
        guard !password.isEmpty, !isSigningIn else { return }
        isSigningIn = true
        errorMessage = nil
        Task {
            do {
                if let member {
                    try await appState.signIn(family: profile, memberId: member.id, password: password)
                } else {
                    try await appState.signIn(profile: profile, password: password)
                }
            } catch {
                errorMessage = AppState.userMessage(for: error)
                password = ""
                isFieldFocused = true
            }
            isSigningIn = false
        }
    }
}
