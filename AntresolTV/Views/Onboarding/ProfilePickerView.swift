import AntresolKit
import SwiftUI

/// "Who's watching?": the profiles from `GET /api/profiles` as avatar tiles. Protected
/// profiles show a lock. A profile that needs a confirmation opens a QR bound to it
/// (`ConfirmProfileView`), with «Enter Password» (for a Family: its own or a member's,
/// `MemberPickerView`); an older core asks the password at once.
struct ProfilePickerView: View {
    /// What is over the picker after a profile was picked.
    private enum Step: Equatable {
        /// An older core: the password at once.
        case password(Profile)
        /// The QR bound to the profile.
        case confirm(Confirming)
        /// «Who is entering the password?» of a Family, from its QR.
        case members(Confirming)
        /// A password from the QR (for a Family: its own, or `member`'s); «Back» returns to the QR.
        case confirmPassword(Confirming, member: FamilySignInMember?)
    }

    /// A profile being confirmed, with what was decided when its QR opened: whether «Enter Password»
    /// is offered, and whether it asks who enters it (a Family's members, `offersMemberPassword`).
    private struct Confirming: Equatable {
        let profile: Profile
        let offersPassword: Bool
        let memberPath: Bool
    }

    @Environment(AppState.self) private var appState
    @State private var profiles: [Profile] = []
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var signInError: String?
    @State private var busyProfileId: Int?
    @State private var step: Step?
    @FocusState private var focusedProfileId: Int?

    var body: some View {
        ZStack {
            OnboardingBackground()
            switch step {
            case .password(let profile):
                PasswordEntryView(profile: profile) { back(to: profile) }
                    .transition(.opacity)
            case .confirm(let confirming):
                ConfirmProfileView(profile: confirming.profile, offersPassword: confirming.offersPassword,
                                   onPassword: { enterPassword(confirming) },
                                   onBack: { back(to: confirming.profile) },
                                   onGone: {
                                       step = nil
                                       Task { await load() }
                                   })
                    .transition(.opacity)
            case .members(let confirming):
                MemberPickerView(family: confirming.profile, members: appState.familyMembers,
                                 onPick: { step = .confirmPassword(confirming, member: $0) },
                                 onBack: { step = .confirm(confirming) })
                    .transition(.opacity)
            case .confirmPassword(let confirming, let member):
                PasswordEntryView(profile: confirming.profile, member: member, cancelTitle: "Back") {
                    step = .confirm(confirming)
                }
                .transition(.opacity)
            case nil:
                picker
                    .transition(.opacity)
            }
        }
        .animation(Theme.Motion.easeOut, value: step)
        .task { await load() }
        // Menu goes back to the session «Switch Profile» opened this over (still signed in), or
        // to the QR code when that is where the picker was opened from.
        .onExitCommand(perform: step == nil ? exitAction : nil)
    }

    /// Back on the picker, on the profile that was picked.
    private func back(to profile: Profile) {
        step = nil
        focusedProfileId = profile.id
    }

    /// «Enter Password» on a profile's QR. A Family whose members have passwords asks who enters it
    /// (its own password is one of the choices when it has one); otherwise the profile's own password.
    private func enterPassword(_ confirming: Confirming) {
        step = confirming.memberPath ? .members(confirming) : .confirmPassword(confirming, member: nil)
    }

    private var exitAction: (() -> Void)? {
        if appState.profileSwitch != nil { return { appState.cancelSwitch() } }
        return appState.supportsPairing ? { appState.signInMethod = .phone } : nil
    }

    private var picker: some View {
        VStack(spacing: 64) {
            VStack(spacing: 20) {
                BrandMark(size: 56)
                Text("Who's watching?")
                    .font(Theme.Typography.pageTitle)
                    .foregroundStyle(Theme.Colors.label)
            }

            content
                .frame(minHeight: 380)

            VStack(spacing: 28) {
                if let server = appState.server {
                    Text("Antresol \(server.version) · \(server.displayName)")
                        .font(Theme.Typography.meta)
                        .foregroundStyle(Theme.Colors.label3)
                }
                // Shown once loading ends, so the focus engine starts on a profile tile.
                if !isLoading || !profiles.isEmpty {
                    HStack(spacing: 28) {
                        if appState.profileSwitch != nil {
                            // Back to the session «Switch Profile» was opened from, still signed in.
                            Button {
                                appState.cancelSwitch()
                            } label: {
                                Label("Cancel", systemImage: "chevron.backward")
                            }
                            .buttonStyle(PillButtonStyle(kind: .glass))
                        }
                        if appState.supportsPairing {
                            Button {
                                appState.signInMethod = .phone
                            } label: {
                                Label("Sign In with Your Phone", systemImage: "qrcode")
                            }
                            .buttonStyle(PillButtonStyle(kind: .glass))
                        }
                        Button {
                            appState.changeServer()
                        } label: {
                            Label("Change Server", systemImage: "server.rack")
                        }
                        .buttonStyle(PillButtonStyle(kind: .glass))
                    }
                }
            }
            .focusSection()
        }
        .padding(.horizontal, Theme.Layout.margin)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && profiles.isEmpty {
            ProgressView()
        } else if let loadError, profiles.isEmpty {
            VStack(spacing: 32) {
                ErrorLine(message: loadError)
                Button("Try Again") { Task { await load() } }
                    .buttonStyle(PillButtonStyle(kind: .primary))
            }
        } else if profiles.isEmpty {
            Text("This server has no profiles yet. Create one in the Antresol web app.")
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Colors.label2)
                .multilineTextAlignment(.center)
        } else {
            VStack(spacing: 40) {
                // One row, like the system's profile pickers: many profiles scroll
                // sideways instead of wrapping below the screen.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 64) {
                        ForEach(profiles) { profile in
                            Button {
                                select(profile)
                            } label: {
                                ProfileTile(profile: profile, isBusy: busyProfileId == profile.id)
                            }
                            .buttonStyle(CardButtonStyle())
                            .focused($focusedProfileId, equals: profile.id)
                            .disabled(busyProfileId != nil)
                        }
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 40)
                    .frame(minWidth: Theme.Layout.contentWidth)
                }
                .scrollClipDisabled()
                .frame(maxWidth: .infinity)
                .focusSection()
                if let signInError {
                    ErrorLine(message: signInError)
                }
            }
        }
    }

    private func load() async {
        guard let client = appState.client else { return }
        isLoading = true
        do {
            // «Вход на ТВ» is asked each time the picker opens; the profiles meanwhile.
            async let mode: Void = appState.refreshSignInMode()
            profiles = try await client.profiles()
            await mode
            appState.profilesLoaded(profiles)
            loadError = nil
            isLoading = false
            // Let the tiles render before moving focus onto the first one.
            await Task.yield()
            // «Switch Profile» starts on the profile it was opened from.
            let current = appState.profileSwitch?.from.id
            focusedProfileId = profiles.contains { $0.id == current } ? current : profiles.first?.id
        } catch {
            if !Task.isCancelled { loadError = AppState.userMessage(for: error) }
        }
        isLoading = false
    }

    private func select(_ profile: Profile) {
        signInError = nil
        busyProfileId = profile.id
        Task {
            do {
                switch try await appState.selectProfile(profile) {
                case .needsPassword:
                    step = .password(profile)
                case .needsConfirmation(let password):
                    step = .confirm(Confirming(profile: profile, offersPassword: password,
                                               memberPath: appState.offersMemberPassword(for: profile)))
                case .signedIn:
                    break
                }
            } catch is CancellationError {
                // the server changed meanwhile: nothing to say
            } catch {
                signInError = AppState.userMessage(for: error)
            }
            busyProfileId = nil
        }
    }
}

/// An avatar with the profile name underneath; a lock marks password-protected profiles. Also the
/// tiles of «Who is entering the password?» (`MemberPickerView`), where one may be dimmed.
struct ProfileTile: View {
    static let width: CGFloat = 240

    let name: String
    let avatar: AvatarView
    var showsLock = false
    var isBusy = false
    /// Cannot be picked (a member without a password).
    var dimmed = false
    /// Lines the name may take (a member's full name wraps; the picker's row keeps one).
    var nameLines = 1

    init(profile: Profile, isBusy: Bool) {
        self.init(name: profile.name, avatar: AvatarView(profile: profile, size: 200), showsLock: profile.hasPassword, isBusy: isBusy)
    }

    init(name: String, avatar: AvatarView, showsLock: Bool = false, isBusy: Bool = false, dimmed: Bool = false, nameLines: Int = 1) {
        self.name = name
        self.avatar = avatar
        self.showsLock = showsLock
        self.isBusy = isBusy
        self.dimmed = dimmed
        self.nameLines = nameLines
    }

    @Environment(\.isCardFocused) private var isFocused

    var body: some View {
        VStack(spacing: 26) {
            avatar
                .overlay {
                    if isBusy {
                        Circle().fill(Theme.Colors.scrimStrong)
                        ProgressView()
                    }
                }
                .overlay(
                    Circle().strokeBorder(Theme.Colors.focusPlate.opacity(isFocused ? 1 : 0), lineWidth: 6)
                        .padding(-12)
                )
                .scaleEffect(isFocused ? Theme.Motion.Focus.tile : 1)
                .focusShadow(Theme.Shadow.tile, isFocused: isFocused)

            HStack(spacing: 10) {
                Text(verbatim: name)
                    .lineLimit(nameLines)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                if showsLock {
                    Image(systemName: "lock.fill")
                        .font(Theme.Typography.glyphMedium)
                        .foregroundStyle(Theme.Colors.label3)
                        .accessibilityLabel(Text("Password protected"))
                }
            }
            .font(Theme.Typography.headline)
            .foregroundStyle(isFocused ? Theme.Colors.label : Theme.Colors.label2)
            .offset(y: isFocused ? 10 : 0)
        }
        .frame(width: Self.width)
        .padding(.vertical, 16)
        .opacity(dimmed ? Theme.Colors.disabled : 1)
    }
}
