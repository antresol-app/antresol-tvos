import AntresolKit
import SwiftUI

/// A profile picked on «Who's watching?» that needs a confirmation: a QR code bound to it, which only
/// its own phone (for a Family, any member's) approves, and «Enter Password» instead when the profile
/// offers one. Menu and «Back» return to the picker. The code is renewed when it expires and stays
/// bound to the profile; when the profile is gone (deleted meanwhile) the picker loads its list again.
struct ConfirmProfileView: View {
    let profile: Profile
    /// «Enter Password» is offered (`ProfileGate`: no for a passwordless adult after a kid).
    let offersPassword: Bool
    let onPassword: () -> Void
    let onBack: () -> Void
    /// The profile is gone: back to the picker, which loads the profiles again.
    let onGone: () -> Void

    @Environment(AppState.self) private var appState
    @State private var state: PairingState = .starting
    /// Bumped by "Get a New Code" after a denial: restarts the session.
    @State private var attempt = 0
    @State private var finishError: String?
    @FocusState private var focus: Action?

    private enum Action: Hashable {
        case newCode, password, back
    }

    static let qrSize: CGFloat = 440

    var body: some View {
        VStack(spacing: 40) {
            Text(title)
                .font(Theme.Typography.pageTitle)
                .foregroundStyle(Theme.Colors.label)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PairingQRPanel(state: state, failed: needsNewCode, size: Self.qrSize, code: .line)

            statusLine
                .frame(minHeight: 36)

            HStack(spacing: 28) {
                if needsNewCode {
                    Button {
                        attempt += 1
                    } label: {
                        Label("Get a New Code", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .focused($focus, equals: .newCode)
                }
                if offersPassword {
                    Button("Enter Password", action: onPassword)
                        .buttonStyle(PillButtonStyle(kind: needsNewCode ? .glass : .primary))
                        .focused($focus, equals: .password)
                }
                Button("Back", action: onBack)
                    .buttonStyle(PillButtonStyle(kind: .glass))
                    .focused($focus, equals: .back)
            }
            .fixedSize()
            .focusSection()
        }
        .padding(.horizontal, Theme.Layout.margin)
        .task(id: attempt) { await run() }
        .onAppear { focus = offersPassword ? .password : .back }
        .onChange(of: needsNewCode) { _, needed in
            if needed { focus = .newCode }
        }
        .onExitCommand(perform: onBack)
    }

    /// «Confirm on Daria's phone»; a Family: «Confirm on any member's phone».
    private var title: String {
        profile.isFamily
            ? String(localized: "Confirm on any member's phone", bundle: .localized)
            : String(localized: "Confirm on \(profile.name)'s phone", bundle: .localized)
    }

    /// The session ended without a sign-in (declined, or the token could not be kept).
    private var needsNewCode: Bool { state == .denied || finishError != nil }

    @ViewBuilder
    private var statusLine: some View {
        if let finishError {
            ErrorLine(message: finishError)
        } else {
            switch state {
            case .approved:
                HStack(spacing: 20) {
                    ProgressView()
                    Text("Approved on the phone. Signing in…")
                        .font(Theme.Typography.meta)
                        .foregroundStyle(Theme.Colors.label2)
                }
            case .denied:
                ErrorLine(message: String(localized: "Sign-in was declined on the phone.", bundle: .localized))
            case .failed(let message, _):
                ErrorLine(message: message)
            default:
                EmptyView()
            }
        }
    }

    private func run() async {
        guard let session = appState.makePairingSession(target: profile.id) else { return }
        finishError = nil
        do {
            let result = try await session.run { new in
                await MainActor.run { state = new }
            }
            switch result {
            case .approved(let token, let user):
                do {
                    try appState.signIn(pairedToken: token, user: user)
                } catch {
                    finishError = AppState.userMessage(for: error)
                }
            case .targetGone:
                onGone()
            case .unsupported:
                // a core without QR sign-in: the password is the way in, if the profile has one
                offersPassword ? onPassword() : onBack()
            default:
                break
            }
        } catch {
            // cancelled: the screen went away
        }
    }
}
