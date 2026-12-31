import AntresolKit
import Foundation
import Observation
import TVServices

/// App-wide session state: which server we talk to and who is signed in.
@MainActor
@Observable
final class AppState {
    enum Phase: Equatable {
        /// Restoring the saved server and token.
        case launching
        /// No server configured yet, or the user asked to change it.
        case needsServer
        /// The saved server did not answer.
        case serverUnreachable(message: String)
        /// Connected; a profile has to be picked (and its password entered).
        case needsProfile
        /// A profile is signed in.
        case signedIn(User)
    }

    /// How the sign-in screen signs a profile in.
    enum SignInMethod: Equatable {
        /// A QR code a signed-in phone approves (the default on a new server).
        case phone
        /// The profile picker and the password, with the remote.
        case remote
    }

    /// What picking a profile led to.
    enum ProfileSelection: Equatable {
        case signedIn
        /// An older core (`legacy`): the profile is protected; ask for its password and call `signIn`.
        case needsPassword
        /// Confirm on a phone with a QR bound to the profile; `password`: «Enter Password» is offered too.
        case needsConfirmation(password: Bool)
    }

    private(set) var phase: Phase = .launching {
        didSet {
            publishSharedSession()
            if case .signedIn(let user) = phase {
                Task { await refreshInterfaceLanguage() }
                reportPlatform(for: user)
            }
            offersFollowPhase(from: oldValue)
        }
    }
    /// «Продолжить на TV»: the offer the banner shows (`offers.current`), redrawn from the coordinator.
    private(set) var offer: Offer?
    /// «Watch» on the offer is waiting for the server.
    private(set) var isAnsweringOffer = false
    /// The TV's offers: asked for at launch, on return, after a pick, on the server's events.
    @ObservationIgnored let offers = OfferCoordinator()
    /// The server's event stream while the app is on screen and a profile is signed in.
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    /// The client `eventTask` listens with.
    @ObservationIgnored private weak var eventClient: APIClient?
    /// The scene is active (`scenePhase == .active`): only then is the stream open.
    @ObservationIgnored private var isOnScreen = false
    /// The profile's interface language as the server keeps it (`GET /api/me/ui-language`):
    /// its `effective` language runs the whole interface — strings, 24-hour time for
    /// Russian, and `Accept-Language` of every request; "" follows the device.
    private(set) var interfaceLanguage: UILanguage?
    /// The app language; changing it also changes the language the server answers in.
    var language: AppLanguage = .stored {
        didSet {
            guard language != oldValue else { return }
            language.persist()
            server?.client.language = language.serverCode
            profileClient?.language = language.serverCode
            publishSharedSession()
        }
    }
    /// The profile's channel-list choices (`GET /api/channels/prefs`); nil until read or on
    /// a server without them (Settings then has no row).
    private(set) var channelPrefs: ChannelPrefs?
    /// Goes up when `channelPrefs` changed here: the TV page fetches its list again (the
    /// server orders it).
    private(set) var channelPrefsRevision = 0
    /// A link (Top Shelf, URL scheme) waiting for the signed-in shell to open it.
    var pendingDeepLink: DeepLink?
    /// A short message for the shell's banner (a failed action outside a page that can
    /// show it). Cleared after a few seconds.
    var notice: String? { timedNotice.message }
    @ObservationIgnored private let timedNotice = TimedNotice()
    /// Grows when the profile's library state changed (watchlist), so Home reloads its
    /// shelves.
    private(set) var libraryRevision = 0
    /// The connected server, once known. Its client never carries a token: it serves
    /// the profile picker and sign-in.
    private(set) var server: ServerConnection? {
        didSet {
            guard server?.serverId != oldValue?.serverId else { return }
            // A new server's own context: the mode it named last, away from home, none of the old server's profiles.
            tvSignIn = TVSignInContext(serverId: server?.serverId, memory: memory)
        }
    }
    /// The signed-in profile's client. Each profile gets its own client with a fixed token,
    /// so requests still in flight when the profile changes (final progress writes,
    /// scrobbles) finish with the token they started with and never leak into the next one.
    private var profileClient: APIClient?
    /// The connection to a typed or found server now being tried (`cancelConnect`).
    @ObservationIgnored private var connecting: Task<Void, Error>?
    /// Where "Cancel" on the server screen returns to.
    private var phaseBeforeServerChange: Phase?
    /// «Switch Profile» opened the picker over this live session: its client, its stored
    /// token and `lastUserId` stay, and its shell stays alive under the picker (`RootView`),
    /// so Menu (or picking it again) returns to where the user was.
    private(set) var profileSwitch: ProfileSwitch?
    /// The `/api/me` check of a 401 now running.
    @ObservationIgnored private var sessionCheck: Task<Void, Never>?
    /// The sign-in screen's method: the QR code first, the profile picker after
    /// "Sign in with the remote" (and after Switch Profile, where the household is at the TV).
    var signInMethod: SignInMethod = .phone
    /// The connected server has QR sign-in (`POST /api/auth/pair/start` exists); an older
    /// one shows the profile picker only.
    private(set) var supportsPairing = true
    /// A sign-in code started by a phone setup, waiting for the sign-in screen.
    @ObservationIgnored private var pendingPairingTicket: PairingTicket?

    /// The connected server's TV sign-in: its «Вход на ТВ», whether the TV is away, the picker's profiles
    /// and the members of the Family being confirmed. A new server gets a new one.
    private(set) var tvSignIn = TVSignInContext(mode: .legacy)
    /// The admin's «Вход на ТВ» as the server named it when «Who's watching?» opened last.
    var signInMode: TVSignInMode { tvSignIn.mode }
    /// The adult members of the Family being confirmed (`selectProfile`), for «Enter Password».
    var familyMembers: [FamilySignInMember] { tvSignIn.familyMembers }
    /// What this TV remembers about its profiles, per server.
    @ObservationIgnored private let memory: TVProfileMemory

    /// «Спрашивать профиль при запуске» (Settings → This Apple TV), kept on this device.
    var askProfileAtLaunch = false {
        didSet { settings.askProfileAtLaunch = askProfileAtLaunch }
    }

    private let settings: AppSettings
    private let tokens: TokenStore
    private let device: DeviceIdentity
    private let platformReporter: PlatformReporter

    init(settings: AppSettings = AppSettings(), tokens: TokenStore = KeychainTokenStore(), device: DeviceIdentity = DeviceIdentity(),
         platformReporter: PlatformReporter = PlatformReporter(), memory: TVProfileMemory = TVProfileMemory()) {
        self.settings = settings
        self.tokens = tokens
        self.memory = memory
        self.device = device
        self.platformReporter = platformReporter
        askProfileAtLaunch = settings.askProfileAtLaunch
        AppLanguage.captureSystemLanguage()
        offers.isPickingProfile = true
        offers.onChange = { [weak self] current in
            guard let self else { return }
            self.offer = current
            self.isAnsweringOffer = self.offers.isAnswering
        }
        offers.onFailure = { [weak self] error in
            guard let self, let message = self.message(for: error) else { return }
            self.showNotice(message)
        }
        offers.onUnauthorized = { [weak self] in self?.handleUnauthorized() }
    }

    /// The signed-in profile's client, or the server's anonymous one before sign-in.
    var client: APIClient? { profileClient ?? server?.client }

    var currentUser: User? {
        if case .signedIn(let user) = phase { return user }
        return nil
    }

    /// Whose shell is alive: the signed-in profile, or the one «Switch Profile» was opened over.
    var shellUser: User? {
        currentUser ?? (phase == .needsProfile ? profileSwitch?.from : nil)
    }

    /// Restores the saved server and profile, validating the stored token with `/api/me`.
    func bootstrap() async {
        guard phase == .launching || isUnreachable else { return }
        phase = .launching
        #if DEBUG
        applyLaunchOverrides()
        #endif
        guard let url = settings.serverURL else {
            phase = .needsServer
            return
        }
        do {
            let connection = try await ServerConnection.connect(to: url, language: language.serverCode)
            server = connection
            settings.serverId = connection.serverId
            #if DEBUG
            await applyForgetOverrides(on: connection)
            #endif
            await restoreProfile(on: connection, coldStart: true)
        } catch {
            phase = .serverUnreachable(message: Self.userMessage(for: error))
        }
    }

    /// Validates a user-entered address with `/api/health` and makes it the current server.
    /// Accepts a host, `host:port` or a full http(s) URL; the port defaults to 8420. A host
    /// away from the home network typed without a scheme is tried over https first. Plain
    /// http to such a host (typed, or after https failed) needs `allowUnencrypted`: without
    /// it the call throws `UnencryptedConnection` before anything is sent or kept, unless https
    /// already showed the host cannot be reached at all (`ServerAddress.connect`).
    /// `cancelConnect` (and cancelling the calling task) ends it with `CancellationError`,
    /// with nothing changed.
    func connect(to address: String, allowUnencrypted: Bool = false) async throws {
        cancelConnect()
        let task = Task { try await resolveAndConnect(to: address, allowUnencrypted: allowUnencrypted) }
        connecting = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// The viewer left the server screen or chose Cancel: a connection still being tried
    /// must not change the server under them later.
    func cancelConnect() {
        connecting?.cancel()
        connecting = nil
    }

    private func resolveAndConnect(to address: String, allowUnencrypted: Bool) async throws {
        let code = language.serverCode
        let (url, connection) = try await ServerAddress.connect(to: address, allowUnencrypted: allowUnencrypted) {
            try await ServerConnection.connect(to: $0, language: code)
        }
        // The answer may have come just before the Cancel.
        try Task.checkCancellation()
        if connection.serverId != server?.serverId {
            settings.lastUserId = nil
        }
        settings.serverURL = url
        settings.serverId = connection.serverId
        server = connection
        supportsPairing = true
        signInMethod = .phone
        phaseBeforeServerChange = nil
        // The switch is made: a late Cancel must not break the profile's restore halfway.
        await Task { await restoreProfile(on: connection) }.value
    }

    /// Shows the server address screen. The current session stays as it is until another
    /// server connects, so the user can go back.
    func changeServer() {
        phaseBeforeServerChange = phase
        phase = .needsServer
    }

    /// Whether the server screen was opened from a running session and can be dismissed.
    var canCancelServerChange: Bool {
        phaseBeforeServerChange != nil
    }

    /// Leaves the server screen without changing anything.
    func cancelServerChange() {
        cancelConnect()
        guard let previous = phaseBeforeServerChange else { return }
        phaseBeforeServerChange = nil
        phase = previous
    }

    /// «Who's watching?» opened: asks the server's «Вход на ТВ» (`GET /api/auth/tv-signin`). A 404 is
    /// an older core (`legacy`); any other failure keeps the mode this server named last («Спрашивать»
    /// when it never named one). The answer is kept for the next failure.
    func refreshSignInMode() async {
        guard let server else { return }
        let serverId = server.serverId
        let mode = await server.client.tvSignInMode(fallback: memory.lastMode(serverId: serverId) ?? .ask)
        guard server.serverId == self.server?.serverId else { return }
        memory.setLastMode(mode, serverId: serverId)
        tvSignIn.mode = mode
        if mode != .legacy {
            let status = try? await server.client.setupStatus()
            guard server.serverId == self.server?.serverId else { return }
            tvSignIn.isAwayFromHome = status?.remote ?? true
        }
    }

    /// The profiles «Who's watching?» loaded.
    func profilesLoaded(_ profiles: [Profile]) {
        tvSignIn.profiles = profiles
    }

    /// Picks a profile on the picker. Whether it needs a confirmation is `ProfileGate`'s answer: an
    /// older core asks a protected profile's password at once (`needsPassword`); otherwise a QR bound
    /// to the profile (`needsConfirmation`). A profile that needs none reuses its stored token when it
    /// is still valid, or signs in directly; a stored token the server refused (`401`) is forgotten,
    /// and the profile asks as if it had none.
    func selectProfile(_ profile: Profile) async throws -> ProfileSelection {
        guard let server else { throw APIError.invalidURL("") }
        // The profile «Switch Profile» was opened from: straight back, no password.
        if profileSwitch?.returnsToCurrent(picking: profile.id) == true {
            cancelSwitch()
            return .signedIn
        }
        // Over plain http another server may hold the address by now: nothing of this one's is sent there.
        if await follow(server, timeout: 15) != .same {
            if server.serverId != self.server?.serverId { throw CancellationError() }
            throw APIError.transport("the server at this address did not say which it is")
        }
        let mode = signInMode
        tvSignIn.familyMembers = []
        if profile.isFamily, mode != .legacy {
            let members = (try? await server.client.familyMembers(familyId: profile.id)) ?? []
            guard server.serverId == self.server?.serverId else { throw CancellationError() }
            tvSignIn.familyMembers = members
        }
        let key = CredentialKey(serverId: server.serverId, userId: profile.id)
        if gate(profile, mode: mode, hasStoredToken: tokens.token(for: key) != nil) == .none, let token = tokens.token(for: key) {
            let candidate = server.profileClient(token: token)
            do {
                let user = try await candidate.me()
                enter(user, client: candidate)
                return .signedIn
            } catch let error as APIError where error.statusCode == 401 {
                // Only the server the token is for may refuse it.
                guard await candidate.isServer(server.serverId) else {
                    throw APIError.transport("another server answers at this address")
                }
                try? tokens.removeToken(for: key)
                memory.forget(profile.id, serverId: server.serverId)
            }
        }
        switch gate(profile, mode: mode, hasStoredToken: tokens.token(for: key) != nil) {
        case .confirm(let password):
            return mode == .legacy ? .needsPassword : .needsConfirmation(password: password)
        case .none:
            try await signIn(profile: profile, password: nil)
            return .signedIn
        }
    }

    /// `ProfileGate` for `profile`: «from» is the live session's kid flag, else the one this TV recorded,
    /// else whether any profile of the picker has a stored token.
    private func gate(_ profile: Profile, mode: TVSignInMode, hasStoredToken: Bool) -> ProfileGate.Need {
        guard let server else { return .none }
        let fromKid = ProfileGate.fromKid(
            sessionIsKid: profileSwitch?.from.isKid,
            storedLastKid: memory.lastKid(serverId: server.serverId),
            hasStoredTokens: tvSignIn.profiles.contains { tokens.token(for: CredentialKey(serverId: server.serverId, userId: $0.id)) != nil }
        )
        return ProfileGate.need(target: profile, mode: mode, fromKid: fromKid, hasStoredToken: hasStoredToken,
                                hasPasswordMembers: tvSignIn.offersMemberPassword(for: profile))
    }

    /// A Family's «Enter Password» may take a member's password (`TVSignInContext.offersMemberPassword`).
    func offersMemberPassword(for profile: Profile) -> Bool {
        tvSignIn.offersMemberPassword(for: profile)
    }

    /// Requests a device token for a profile; it is kept in the Keychain per server and profile.
    func signIn(profile: Profile, password: String?) async throws {
        guard let server else { throw APIError.invalidURL("") }
        let response = try await server.client.signIn(userId: profile.id, password: password, device: device.info)
        try tokens.setToken(response.token, for: CredentialKey(serverId: server.serverId, userId: profile.id))
        enter(response.user, client: server.profileClient(token: response.token))
    }

    /// Signs a Family in with one of its members' password (`memberId`).
    func signIn(family: Profile, memberId: Int, password: String) async throws {
        guard let server else { throw APIError.invalidURL("") }
        let response = try await server.client.signIn(userId: family.id, password: password, memberId: memberId, device: device.info)
        try tokens.setToken(response.token, for: CredentialKey(serverId: server.serverId, userId: family.id))
        enter(response.user, client: server.profileClient(token: response.token))
    }

    /// Finishes a QR sign-in: the token a phone approved is a normal device token, kept
    /// like one from the password sign-in.
    func signIn(pairedToken token: String, user: User) throws {
        guard let server else { throw APIError.invalidURL("") }
        try tokens.setToken(token, for: CredentialKey(serverId: server.serverId, userId: user.id))
        enter(user, client: server.profileClient(token: token))
    }

    /// `user` signed in with `client`: it ends a pending «Switch Profile», becomes the active profile
    /// this TV remembers (and whether it is a kid's), and the profile left is retired.
    private func enter(_ user: User, client: APIClient) {
        let left = takeSwitch()
        profileClient = client
        settings.lastUserId = user.id
        if let server { memory.recordActive(user, serverId: server.serverId) }
        phase = .signedIn(user)
        retire(left, signedInAs: user.id)
    }

    /// Tells the server this Apple TV is a TV when the signed-in token has not said so yet (a token
    /// from before the app sent `platform`). Once per profile and server (`PlatformReporter`); an
    /// older server that has no such call, or a failed request, is ignored and asked again next start.
    private func reportPlatform(for user: User) {
        guard let client = profileClient, let serverId = server?.serverId,
              !platformReporter.isReported(serverId: serverId, userId: user.id)
        else { return }
        let platform = device.info.platform
        let reporter = platformReporter
        Task { await reporter.reportIfNeeded(client: client, platform: platform, serverId: serverId, userId: user.id) }
    }

    /// Ends a pending «Switch Profile» because another profile is signing in: its session (to retire).
    private func takeSwitch() -> (change: ProfileSwitch, client: APIClient?)? {
        guard let change = profileSwitch else { return nil }
        profileSwitch = nil
        return (change, profileClient)
    }

    /// After `userId` signed in. «Помнить всех» keeps every token. Otherwise the profile left from
    /// «Switch Profile» is retired as before: a password profile's token is revoked with its own Bearer
    /// and forgotten, a passwordless one stays for a quick switch back. In «Спрашивать» the tokens kept
    /// while the server remembered everyone go too: every remembered profile with a password but the
    /// one coming in (`ProfileGate.sweptOnSwitch`).
    private func retire(_ left: (change: ProfileSwitch, client: APIClient?)?, signedInAs userId: Int) {
        guard let server, signInMode != .remember else { return }
        let serverId = server.serverId
        var revoked: Set<Int> = []
        if let left, left.change.revokesLeftToken(signedInAs: userId) {
            revoked.insert(left.change.from.id)
            try? tokens.removeToken(for: CredentialKey(serverId: serverId, userId: left.change.from.id))
            memory.forget(left.change.from.id, serverId: serverId)
            if let client = left.client {
                Task { try? await client.signOut() }
            }
        }
        let swept = ProfileGate.sweptOnSwitch(mode: signInMode, remembered: memory.remembered(serverId: serverId),
                                              profiles: tvSignIn.profiles, incoming: userId)
        for id in swept where !revoked.contains(id) {
            let key = CredentialKey(serverId: serverId, userId: id)
            if let token = tokens.token(for: key) {
                let client = server.profileClient(token: token)
                Task { try? await client.signOut() }
            }
            try? tokens.removeToken(for: key)
            memory.forget(id, serverId: serverId)
        }
    }

    /// Set up from a phone (`POST /setup` on this TV): resolves `address` as a typed one
    /// (`ServerAddress.connect`: https first, plain http to a host away from home only with
    /// `allowUnencrypted`) and checks it with `/api/health` (and that it is the server
    /// `serverId` names, when the phone sent one), starts QR sign-in on it, then saves it as
    /// this TV's server and shows the sign-in screen with that code; the phone approves it
    /// next. Throws `TVSetupFailure`; nothing changes on a failure.
    func setUpFromPhone(server address: String, serverId: String?, allowUnencrypted: Bool) async throws -> TVSetupAnswer {
        let code = language.serverCode
        let url: URL
        let connection: ServerConnection
        do {
            (url, connection) = try await ServerAddress.connect(to: address, allowUnencrypted: allowUnencrypted) {
                try await ServerConnection.connect(to: $0, language: code)
            }
        } catch {
            throw TVSetupFailure.classify(error)
        }
        guard !connection.serverId.isEmpty else { throw TVSetupFailure.notAntresol }
        if let serverId, serverId.lowercased() != connection.serverId.lowercased() {
            throw TVSetupFailure.serverMismatch
        }
        // A fresh server without profiles: nobody could approve the sign-in.
        if let status = try? await connection.client.setupStatus(), status.needsSetup {
            throw TVSetupFailure.notSetUp
        }
        let ticket: PairingTicket
        do {
            ticket = try await connection.client.pairStart(device: device.info)
        } catch let error as APIError where error.statusCode == 404 || error.statusCode == 405 {
            // An Antresol server older than QR sign-in: keep it, the picker is the way in.
            adopt(connection, url: url)
            pairingUnsupported()
            phase = .needsProfile
            throw TVSetupFailure.pairingUnsupported
        } catch {
            throw TVSetupFailure.classify(error)
        }
        adopt(connection, url: url)
        pendingPairingTicket = ticket
        phase = .needsProfile
        return TVSetupAnswer(code: ticket.code, sid: ticket.serverId.isEmpty ? connection.serverId : ticket.serverId,
                             server: url.absoluteString, device: device.info.name)
    }

    /// Makes `connection` this TV's server for a sign-in by phone: whoever the phone
    /// approves signs in, so the previous profile is left.
    private func adopt(_ connection: ServerConnection, url: URL) {
        cancelConnect()
        settings.serverURL = url
        settings.serverId = connection.serverId
        settings.lastUserId = nil
        server = connection
        profileClient = nil
        profileSwitch = nil
        supportsPairing = true
        signInMethod = .phone
        phaseBeforeServerChange = nil
    }

    /// The code a phone setup started, for the sign-in screen to poll (once).
    func takePendingPairingTicket() -> PairingTicket? {
        defer { pendingPairingTicket = nil }
        return pendingPairingTicket
    }

    /// Runs a QR sign-in to its end; an approval signs the profile in. The end state, and what to
    /// show when the approved token could not be kept (the screen then offers a new code).
    /// A code bound to `target` that a phone approved for another profile (an older core ignores the
    /// binding) signs nobody in: its token is revoked and not kept.
    func runPairing(_ session: PairingSession, target: Int? = nil, initial: PairingTicket? = nil,
                    update: @escaping @Sendable (PairingState) async -> Void) async throws -> (result: PairingState, finishError: String?) {
        let result = try await session.run(initial: initial, update: update)
        guard case .approved = result else { return (result, nil) }
        let revoking = server
        guard let (token, user) = await result.approval(boundTo: target, revokingOther: { token in
            // the approved token of another profile is revoked at once, with its own Bearer
            if let client = revoking?.profileClient(token: token) { try? await client.signOut() }
        }) else {
            return (result, String(localized: "The phone approved another profile. Try again.", bundle: .localized))
        }
        // A code renewed by a new server at the address: its token is kept under its own id.
        if let server { await follow(server) }
        do {
            try signIn(pairedToken: token, user: user)
            return (result, nil)
        } catch {
            return (result, Self.userMessage(for: error))
        }
    }

    /// The TV's side of QR sign-in on the connected server (nil before a server is). With `target`
    /// every code is bound to that profile: only its own phone (any member's, for a Family) approves it.
    func makePairingSession(target: Int? = nil) -> PairingSession? {
        guard let server else { return nil }
        return PairingSession(api: server.client, device: device.info, targetUserId: target, describe: { AppState.userMessage(for: $0) })
    }

    /// The server turned out to have no QR sign-in: the picker is the only way in.
    func pairingUnsupported() {
        supportsPairing = false
        signInMethod = .remote
    }

    /// Reads the signed-in profile again (`/api/me`): its photo, name or kid flag may have
    /// changed on the web while the TV stayed on. Errors leave the profile as it is (a 401
    /// reaches `handleUnauthorized` through the client).
    func refreshUser() async {
        guard let client = profileClient, let current = currentUser,
              let user = try? await client.me(), user.id == current.id, user != current,
              client === profileClient
        else { return }
        if user.isKid != current.isKid, let server {
            memory.setLastKid(user.isKid, serverId: server.serverId)
        }
        phase = .signedIn(user)
    }

    /// The profile's separate histories (`GET /api/me/managed`), for the picker.
    func managedAccounts() async throws -> [ManagedAccount] {
        guard let client = profileClient else { return [] }
        return try await client.managedAccounts()
    }

    /// «Отдельная история на этом устройстве»: switches this Apple TV's history and puts
    /// the answer into the signed-in user. The shell is keyed by it (`RootView`), so Home,
    /// Continue Watching and every page load again for the new history, and the Top Shelf
    /// follows.
    func setDeviceHistory(_ change: DeviceHistoryChange) async throws {
        guard let client = profileClient, var user = currentUser else { return }
        let history = try await client.setDeviceHistory(change)
        // The profile may have changed meanwhile: then this answer is not the current user's.
        guard client === profileClient, currentUser?.id == user.id else { return }
        user.deviceHistory = history
        phase = .signedIn(user)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// A new separate history named `name`, then this Apple TV writes into it.
    func createDeviceHistory(named name: String) async throws {
        guard let client = profileClient else { return }
        let account = try await client.createManagedAccount(name: name)
        try await setDeviceHistory(.on(accountId: account.id))
    }

    /// Reads the profile's interface language and switches the app to it.
    func refreshInterfaceLanguage() async {
        guard let client = profileClient, let value = try? await client.uiLanguage() else { return }
        applyInterfaceLanguage(value)
    }

    /// «Язык интерфейса»: "" (as the profile), "ru" or "en", saved for the profile.
    func setInterfaceLanguage(_ language: String) async throws {
        guard let client = profileClient else { return }
        applyInterfaceLanguage(try await client.setUILanguage(language))
    }

    /// Reads the profile's channel-list choices (Settings shows them).
    func refreshChannelPrefs() async {
        guard let client = profileClient else { return }
        let prefs = try? await client.channelPrefs()
        guard client === profileClient else { return }
        channelPrefs = prefs
    }

    /// «Избранные каналы первыми»: saved for the profile; the TV page reloads its list.
    func setFavoritesFirst(_ on: Bool) async throws {
        guard let client = profileClient else { return }
        let saved = try await client.setChannelPrefs(ChannelPrefs(favoritesFirst: on))
        guard client === profileClient else { return }
        channelPrefs = saved
        channelPrefsRevision += 1
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    private func applyInterfaceLanguage(_ value: UILanguage) {
        interfaceLanguage = value
        language = AppLanguage(rawValue: value.effective) ?? .system
    }

    /// Opens the profile picker over the live session (the shell's avatar entry, and Settings'
    /// «Switch Profile»): nothing is revoked or forgotten (its client, token and `lastUserId`
    /// stay), so `cancelSwitch` returns to it and a restart is still signed in. Cancelling a
    /// password page signs nobody in, so the session stays as it was.
    func switchProfile() {
        guard server != nil, let user = currentUser, profileClient != nil else { return }
        openPicker(over: user)
    }

    private func openPicker(over user: User) {
        profileSwitch = ProfileSwitch(from: user)
        signInMethod = .remote
        phase = .needsProfile
    }

    /// Menu on the picker «Switch Profile» opened: back to that session, where the user was.
    func cancelSwitch() {
        guard let change = profileSwitch, profileClient != nil else { return }
        profileSwitch = nil
        phase = .signedIn(change.from)
    }

    /// «Выйти»: revokes the current token on the server and forgets the profile on this TV. Whether it
    /// was a kid's stays recorded: the next profile is guarded as after a kid.
    func signOut() async {
        guard let server, let user = currentUser, let profileClient else { return }
        try? await profileClient.signOut()
        try? tokens.removeToken(for: CredentialKey(serverId: server.serverId, userId: user.id))
        memory.forget(user.id, serverId: server.serverId)
        leaveProfile()
    }

    /// Who answers at `server`'s address. When it is another Antresol server (reinstalled, a new
    /// database, another machine), it is joined anew, as a relaunch would join it: its sign-in screen.
    /// The old server's tokens stay stored under its id and are sent nowhere.
    @discardableResult
    private func follow(_ server: ServerConnection, timeout: TimeInterval = 5) async -> ServerIdentity {
        let (identity, health) = await server.client.identify(server.serverId, timeout: timeout)
        guard identity == .another, let health,
              // the connection asked about is still the current one (not the same server joined at another
              // address meanwhile), and the viewer is not choosing a server
              server.client === self.server?.client, phaseBeforeServerChange == nil
        else { return identity }
        adopt(ServerConnection(url: server.url, language: language.serverCode, health: health), url: server.url)
        phase = .needsProfile
        return identity
    }

    /// Called when any request reports `401`. That alone ends nothing: `/api/me` is asked with
    /// the same token, and only its `401`, from the address still being that server, signs the
    /// profile out (the token was revoked). From another server it moves the app to that one.
    func handleUnauthorized() {
        guard sessionCheck == nil, let client = profileClient, let serverId = server?.serverId, shellUser != nil else { return }
        sessionCheck = Task { [weak self] in
            let check = await client.checkSession(serverId: serverId)
            guard let self else { return }
            defer { self.sessionCheck = nil }
            // Another profile signed in meanwhile: its session is not the one checked.
            guard check != .kept, client === self.profileClient, let server = self.server, let user = self.shellUser else { return }
            if check == .anotherServer {
                await self.follow(server)
                return
            }
            try? self.tokens.removeToken(for: CredentialKey(serverId: server.serverId, userId: user.id))
            self.leaveProfile()
        }
    }

    private func leaveProfile() {
        profileSwitch = nil
        profileClient = nil
        settings.lastUserId = nil
        phase = .needsProfile
    }

    // MARK: - «Продолжить на TV»

    /// The scene became active (`initial`: the app's first frame) or left the screen. On screen the event
    /// stream runs and, back from the home screen or standby, the offer is asked for again; off screen
    /// nothing is subscribed.
    func scenePhaseChanged(active: Bool) {
        let returning = active && !isOnScreen
        isOnScreen = active
        syncEventStream()
        if returning, currentUser != nil {
            Task { await offers.check(.resume) }
        }
    }

    /// The offers follow who is signed in: nothing while «Кто смотрит?» is open (or before a profile is
    /// in), the signed-in profile's client otherwise; a pick asks for the offer (`profileChosen`), and so
    /// does the start of the app (`launch`).
    private func offersFollowPhase(from old: Phase) {
        offers.isPickingProfile = currentUser == nil
        if case .signedIn = phase {
            offers.setServiceIfChanged(profileClient)
        } else if profileClient == nil {
            offers.setServiceIfChanged(nil)
        }
        syncEventStream()
        guard currentUser != nil else { return }
        switch old {
        case .signedIn:
            break // the same profile again (its photo, its history): nothing new to ask
        case .needsProfile:
            Task { await offers.check(.profileChosen) }
        case .launching, .needsServer, .serverUnreachable:
            Task { await offers.check(.launch) }
        }
    }

    /// Opens the event stream when the app is on screen with a signed-in profile, and closes it
    /// otherwise (the background, «Кто смотрит?», sign-out); another profile gets a new one.
    private func syncEventStream() {
        let wanted = isOnScreen && currentUser != nil ? profileClient : nil
        if let wanted, wanted === eventClient, eventTask != nil { return }
        if wanted == nil, eventTask == nil { return }
        eventTask?.cancel()
        eventTask = nil
        eventRefusals.opening(for: wanted)
        eventClient = wanted
        guard let client = wanted else { return }
        let offers = offers
        let refusals = eventRefusals
        eventTask = Task { [weak self] in
            let events = EventStream.start(
                client: client,
                // Every (re)connection: an offer sent while the stream was down was missed.
                onConnected: {
                    Task { @MainActor in
                        refusals.connected()
                        await offers.check(.event)
                    }
                },
                // `offers.onUnauthorized` is `handleUnauthorized`, on the main actor.
                onUnauthorized: { Task { @MainActor in offers.onUnauthorized?() } }
            )
            for await event in events {
                self?.handle(event)
            }
            // The stream ended by itself (a `401`): `handleUnauthorized` asks `/api/me`; a profile that
            // is still signed in after it gets a new stream, after the stream's usual wait (1, 2, 4 … 60 s;
            // only a connection, another profile or sign-out starts the count again).
            guard !Task.isCancelled else { return }
            let wait = refusals.nextWait()
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            await self.sessionCheck?.value
            guard !Task.isCancelled, self.eventClient === client else { return }
            self.eventTask = nil
            self.eventClient = nil
            self.syncEventStream()
        }
    }

    /// Set by the shell's `AddonWays`: the server said its addons changed.
    @ObservationIgnored var onAddonsChanged: (() -> Void)?
    /// An event of the server's stream.
    func handle(_ event: ServerEvent) {
        offers.onEvent(event)
        if event.type == ServerEvent.addonsChanged { onAddonsChanged?() }
    }

    /// Streams of `eventClient` that ended by itself (a `401`) since its last connection: the wait before the
    /// next one grows with it (`StreamRefusals`); a plain restart keeps the count.
    @ObservationIgnored private let eventRefusals = StreamRefusals()

    /// Shows `message` in the shell's banner for a few seconds.
    func showNotice(_ message: String) {
        timedNotice.show(message)
    }

    /// Records a change to the profile's library state (for example the watchlist).
    func libraryChanged() {
        libraryRevision += 1
    }

    /// Routes a failed request to a message to show. A `401` also asks `/api/me`
    /// (`handleUnauthorized`), which signs the profile out to the picker only when it is `401` too.
    func message(for error: Error) -> String? {
        if let error = error as? APIError, error.statusCode == 401 {
            handleUnauthorized()
        }
        return Self.userMessage(for: error)
    }

    /// A localized, non-technical description of a failure: the server's own message
    /// when it sent one (in the app language), otherwise a plain explanation.
    nonisolated static func userMessage(for error: Error) -> String {
        if let error = error as? APIError {
            switch error {
            case .unauthorized(let message):
                return message ?? String(localized: "Sign in again to continue.", bundle: .localized)
            case .server(let status, let message, _, _):
                if let message, !message.isEmpty { return message }
                if status == 404 { return String(localized: "This item is no longer in the library.", bundle: .localized) }
                if status >= 500 { return String(localized: "The server had a problem. Try again in a moment.", bundle: .localized) }
                return String(localized: "The server couldn't complete the request.", bundle: .localized)
            case .decoding:
                return String(localized: "Unexpected response from the server.", bundle: .localized)
            case .transport:
                return String(localized: "Couldn't reach the server. Check that it is running and on the same network.", bundle: .localized)
            case .invalidURL:
                return String(localized: "That doesn't look like a server address.", bundle: .localized)
            }
        }
        if error is URLError {
            return String(localized: "Couldn't reach the server. Check that it is running and on the same network.", bundle: .localized)
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return String(localized: "Something went wrong. Try again.", bundle: .localized)
    }

    #if DEBUG
    /// UI-test hooks, passed as launch arguments (`-AntresolResetSession YES`,
    /// `-AntresolServerURL <address>`, `-AntresolOpenURL <antresol://…>`): start from a clean
    /// session (with «Ask Who's Watching at Launch» off again) and/or a given server, and open a link once signed in.
    private func applyLaunchOverrides() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "AntresolResetSession") {
            settings.serverURL = nil
            settings.lastUserId = nil
            // «Спрашивать профиль при запуске» belongs to the device, but a clean session starts from its default.
            askProfileAtLaunch = false
        }
        if let address = defaults.string(forKey: "AntresolServerURL"), let url = ServerAddress.normalize(address) {
            settings.serverURL = url
        }
        if let link = defaults.string(forKey: "AntresolOpenURL").flatMap(URL.init(string:)) {
            open(link)
        }
    }

    /// UI-test hooks applied once the server is known: `-AntresolForgetProfiles YES` forgets every
    /// profile's token on it and what the TV remembers about them; `-AntresolForgetTVMemory YES` only
    /// the latter (a session signed in before the TV recorded anything).
    private func applyForgetOverrides(on connection: ServerConnection) async {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "AntresolForgetProfiles"), let profiles = try? await connection.client.profiles() {
            for profile in profiles {
                try? tokens.removeToken(for: CredentialKey(serverId: connection.serverId, userId: profile.id))
            }
        }
        if defaults.bool(forKey: "AntresolForgetProfiles") || defaults.bool(forKey: "AntresolForgetTVMemory") {
            memory.reset(serverId: connection.serverId)
        }
    }
    #endif

    private var isUnreachable: Bool {
        if case .serverUnreachable = phase { return true }
        return false
    }

    /// Signs the saved profile back in. At a start of the app (`coldStart`) with «Спрашивать профиль при
    /// запуске» on, the picker opens over it instead (`LaunchProfilePolicy`): Cancel there returns to it.
    private func restoreProfile(on connection: ServerConnection, coldStart: Bool = false) async {
        profileSwitch = nil
        guard let userId = settings.lastUserId,
              let token = tokens.token(for: CredentialKey(serverId: connection.serverId, userId: userId))
        else {
            profileClient = nil
            phase = .needsProfile
            return
        }
        let candidate = connection.profileClient(token: token)
        do {
            let user = try await candidate.me()
            profileClient = candidate
            // a session from before the TV recorded its profiles is recorded now
            memory.recordActive(user, serverId: connection.serverId)
            if LaunchProfilePolicy.asks(setting: askProfileAtLaunch, coldStart: coldStart, hasProfile: true) {
                // The Top Shelf keeps this profile's session under the picker: written now with the
                // server's id, which one saved by an older version lacks and the extension asks for.
                shareSession(of: user, token: token, on: connection)
                openPicker(over: user)
            } else {
                phase = .signedIn(user)
            }
        } catch let error as APIError where error.statusCode == 401 {
            try? tokens.removeToken(for: CredentialKey(serverId: connection.serverId, userId: userId))
            profileClient = nil
            phase = .needsProfile
        } catch {
            profileClient = nil
            phase = .serverUnreachable(message: Self.userMessage(for: error))
        }
    }

    /// Opens an `antresol://` URL once a profile is signed in.
    func open(_ url: URL) {
        if let link = DeepLink(url: url) {
            pendingDeepLink = link
        }
    }

    /// Shares the signed-in session with the Top Shelf extension (or clears it) and asks
    /// the system to reload the Top Shelf when that changed. While nobody signed out (starting up,
    /// «Who's watching?» over a live session, the server away or being changed) the last profile's
    /// shelf stays (`TopShelfSessionAction`); picking another profile replaces it.
    private func publishSharedSession() {
        let action = TopShelfSessionAction.after(
            signedIn: currentUser != nil,
            launching: phase == .launching,
            pickerOverSession: phase == .needsProfile && profileSwitch != nil,
            serverUnreachable: isUnreachable,
            changingServer: phase == .needsServer && phaseBeforeServerChange != nil
        )
        guard action != .keep else { return }
        if action == .publish, case .signedIn(let user) = phase, let server, let token = profileClient?.token {
            shareSession(of: user, token: token, on: server)
        } else if SharedSessionStore.clear() {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }

    private func shareSession(of user: User, token: String, on server: ServerConnection) {
        let session = SharedSession(serverURL: server.url, userId: user.id, language: language.serverCode, serverId: server.serverId)
        if SharedSessionStore.save(session, token: token) {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }
}

/// A server that answered `/api/health`.
struct ServerConnection {
    let client: APIClient
    let serverId: String
    let version: String

    init(client: APIClient, health: ServerHealth) {
        self.client = client
        serverId = health.serverId
        version = health.version
    }

    /// The server at `url` that has already answered `health`.
    init(url: URL, language: String, health: ServerHealth) {
        self.init(client: APIClient(baseURL: url, language: language), health: health)
    }

    var url: URL { client.baseURL }

    /// "host:port" for display.
    var displayName: String { ServerAddress.displayName(client.baseURL) }

    /// A client for one signed-in profile on this server.
    func profileClient(token: String) -> APIClient {
        APIClient(baseURL: client.baseURL, token: token, language: client.language)
    }

    static func connect(to url: URL, language: String) async throws -> ServerConnection {
        let client = APIClient(baseURL: url, language: language)
        return ServerConnection(client: client, health: try await client.health())
    }
}
