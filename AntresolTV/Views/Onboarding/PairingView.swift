import AntresolKit
import SwiftUI

/// "Sign in with your phone": the server's QR code and the code as text. A signed-in
/// phone approves (the Antresol app's scanner, or the phone camera opening the server's
/// `/pair` page) and this Apple TV is signed in to that profile with a normal device token.
/// The code is renewed when it expires; the profile picker stays one press away.
struct PairingView: View {
    @Environment(AppState.self) private var appState
    @State private var state: PairingState = .starting
    /// Bumped by "Get a New Code" after a denial: restarts the session.
    @State private var attempt = 0
    @State private var finishError: String?
    @FocusState private var focus: Action?

    private enum Action: Hashable {
        case newCode, remote, changeServer
    }

    var body: some View {
        ZStack {
            OnboardingBackground()
            HStack(alignment: .center, spacing: 120) {
                instructions
                    .frame(width: 900, alignment: .leading)
                codePanel
            }
            .padding(.horizontal, Theme.Layout.margin)
        }
        .task(id: attempt) { await run() }
        .onAppear { focus = .remote }
        .onChange(of: needsNewCode) { _, needed in
            if needed { focus = .newCode }
        }
        // No exit command: this is the root of the sign-in flow, so Menu leaves the app.
    }

    // MARK: Text and actions

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 36) {
            BrandMark()
            Text("Sign in with your phone")
                .font(Theme.Typography.pageTitle)
                .foregroundStyle(Theme.Colors.label)
                .fixedSize(horizontal: false, vertical: true)
            Text(hint)
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Colors.label2)
                .fixedSize(horizontal: false, vertical: true)

            PairingStatusLine(state: state, finishError: finishError)
                .frame(minHeight: 44, alignment: .leading)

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
                Button {
                    appState.signInMethod = .remote
                } label: {
                    Label("Sign In with the Remote", systemImage: "person.2")
                }
                .buttonStyle(PillButtonStyle(kind: .glass))
                .focused($focus, equals: .remote)

                // Three pills do not fit the column: with "Get a New Code" up, the server
                // screen is reached after a new code, or from the profile picker.
                if !needsNewCode {
                    Button {
                        appState.changeServer()
                    } label: {
                        Label("Change Server", systemImage: "server.rack")
                    }
                    .buttonStyle(PillButtonStyle(kind: .glass))
                    .focused($focus, equals: .changeServer)
                }
            }
            .fixedSize()
            .focusSection()

            if let server = appState.server {
                Text("Antresol \(server.version) · \(server.displayName)")
                    .font(Theme.Typography.meta)
                    .foregroundStyle(Theme.Colors.label3)
            }
        }
    }

    /// The session ended without a sign-in (declined, or the token could not be kept).
    private var needsNewCode: Bool { state == .denied || finishError != nil }

    /// "Scan … or open <host>/pair and type the code".
    private var hint: String {
        let page = ticket?.pairPage ?? appState.server.map { ServerAddress.displayName($0.url) + "/pair" } ?? "/pair"
        return String(localized: "Scan the code with your phone's camera or in the Antresol app (Sign In on a TV). Or open \(page) on a phone signed in to Antresol and type the code.", bundle: .localized)
    }

    // MARK: The code

    private var ticket: PairingTicket? {
        if case .waiting(let ticket) = state { return ticket }
        return nil
    }

    private var codePanel: some View {
        PairingQRPanel(state: state, failed: needsNewCode, size: Self.qrSize, code: .large)
    }

    static let qrSize: CGFloat = 520

    /// "4:32".
    static func countdown(until end: Date, now: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Session

    private func run() async {
        guard let session = appState.makePairingSession() else { return }
        finishError = nil
        do {
            let (result, error) = try await appState.runPairing(session, initial: appState.takePendingPairingTicket()) { new in
                await MainActor.run { state = new }
            }
            finishError = error
            if result == .unsupported {
                appState.pairingUnsupported()
            }
        } catch {
            // cancelled: the screen went away
        }
    }
}

#Preview {
    PairingView()
        .environment(AppState())
}

/// The QR of a sign-in code and the code as text, or its place while there is none (a spinner, or
/// the state's symbol): the sign-in screen's panel, and the confirmation of a profile's (`ConfirmProfileView`).
struct PairingQRPanel: View {
    /// How the code shows under the QR.
    enum Code {
        /// Large, with its countdown (the sign-in screen).
        case large
        /// One line, «or code ABC 234 in the app».
        case line
    }

    let state: PairingState
    /// The session ended without a sign-in (declined, or the token could not be kept).
    let failed: Bool
    var size: CGFloat = PairingView.qrSize
    var code: Code = .large

    private var ticket: PairingTicket? {
        if case .waiting(let ticket) = state { return ticket }
        return nil
    }

    var body: some View {
        VStack(spacing: code == .large ? 40 : 32) {
            if let ticket {
                QRCodeView(text: ticket.url, size: size)
                    .transition(.opacity)
                switch code {
                case .large:
                    VStack(spacing: 12) {
                        Text(verbatim: ticket.displayCode)
                            .font(Theme.Typography.pairingCode)
                            .tracking(6)
                            .foregroundStyle(Theme.Colors.label)
                            .accessibilityLabel(Text(verbatim: ticket.code.map(String.init).joined(separator: " ")))
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("Code expires in \(PairingView.countdown(until: ticket.expiresAt, now: context.date))")
                                .font(Theme.Typography.meta)
                                .monospacedDigit()
                                .foregroundStyle(Theme.Colors.label3)
                        }
                    }
                case .line:
                    Text("or code \(ticket.displayCode) in the app")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.label2)
                        .fixedSize()
                }
            } else {
                placeholder
            }
        }
        .frame(width: size)
        .animation(Theme.Motion.easeOut, value: ticket?.code)
    }

    /// The QR's place while there is no code: a spinner, or the state's symbol.
    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
                .fill(Theme.Colors.fillSecondary)
            if failed {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 120, weight: .light))
                    .foregroundStyle(Theme.Colors.label3)
            } else if case .approved = state {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 120, weight: .light))
                    .foregroundStyle(Theme.Colors.label2)
            } else {
                ProgressView()
            }
        }
        .frame(width: size, height: size)
    }
}

/// Where a QR sign-in stands, in a line under its text: approved and signing in, declined, a failure
/// (retried by the session), or the approved token that could not be kept (`finishError`).
struct PairingStatusLine: View {
    let state: PairingState
    let finishError: String?

    var body: some View {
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
}
