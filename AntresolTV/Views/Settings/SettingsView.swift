import AntresolKit
import SwiftUI

/// The profile tab: who is signed in (switch profile, sign out), playback preferences, this
/// Apple TV's separate history, the language, and about. Choices open their own page, like the tvOS Settings app. The
/// server itself is the web app's business: it is not shown here.
struct SettingsView: View {
    let user: User

    var body: some View {
        NavigationStack {
            SettingsPage(user: user)
                // «My Requests» opens the pages of the titles in it.
                .navigationDestination(for: Route.self) { RoutePage(route: $0) }
        }
    }
}

private struct SettingsPage: View {
    let user: User

    @Environment(AppState.self) private var appState
    @Environment(KidRequests.self) private var requests
    @Environment(\.locale) private var locale
    @AppStorage(PlayerPreferences.Key.quality) private var quality: VideoQuality = .auto
    @AppStorage(PlayerPreferences.Key.dataSaver) private var dataSaver = false
    @AppStorage(PlayerPreferences.Key.audioLanguage) private var audioLanguage: String?
    @AppStorage(PlayerPreferences.Key.subtitleLanguage) private var subtitleLanguage: String?
    @AppStorage(PlayerPreferences.Key.autoplayNext) private var autoplayNext = true
    @State private var isConfirmingSignOut = false

    /// Languages offered for audio and subtitles (two-letter codes, as the player stores them).
    private static let mediaLanguages = ["en", "ru", "uk", "de", "fr", "es", "it", "pt", "pl", "ja", "ko", "zh"]

    var body: some View {
        HStack(alignment: .top, spacing: 110) {
            profileColumn
                .frame(width: 520)
                .padding(.top, 90)
                .focusSection()

            ScrollView {
                VStack(alignment: .leading, spacing: 60) {
                    if user.isKid && user.canRequest { requestsSection }
                    videoSection
                    playbackSection
                    if appState.channelPrefs != nil { tvSection }
                    deviceSection
                    languageSection
                    aboutSection
                }
                .padding(.vertical, 80)
                .padding(.horizontal, 24)
            }
            // A scroll view draws into the safe area the tab bar occupies; masking it to its
            // frame, with a short fade at the top, lets rows scrolled up fade out below the
            // tab bar instead of sliding under it. The padding above leaves room for the
            // focused row's lift.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 64)
                    Color.black
                }
            }
            .focusSection()
        }
        .padding(.horizontal, Theme.Layout.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.Colors.background)
        .task { await appState.refreshChannelPrefs() }
        .confirmationDialog("Sign out of this profile?", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                Task { await appState.signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This Apple TV is removed from the profile's devices.")
        }
    }

    // MARK: Profile

    private var profileColumn: some View {
        VStack(spacing: 28) {
            AvatarView(user: user, size: 260)
            Text(verbatim: user.name)
                .font(Theme.Typography.pageTitle)
                .foregroundStyle(Theme.Colors.label)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(role)
                .font(Theme.Typography.meta)
                .foregroundStyle(Theme.Colors.label2)
            VStack(spacing: 24) {
                Button {
                    appState.switchProfile()
                } label: {
                    Label("Switch Profile", systemImage: "person.2")
                        .frame(minWidth: 360)
                }
                Button {
                    isConfirmingSignOut = true
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        .frame(minWidth: 360)
                }
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
            .padding(.top, 24)
        }
    }

    private var role: LocalizedStringKey {
        if user.isAdmin { return "Administrator" }
        if user.isKid {
            if let rating = user.maxRating, !rating.isEmpty {
                return "Kid profile · up to \(rating)"
            }
            return "Kid profile"
        }
        return "Profile"
    }

    // MARK: Requests

    /// «My Requests» (a kid who may ask a parent for titles the library lacks).
    private var requestsSection: some View {
        SettingsSection("Requests") {
            NavigationLink {
                MyRequestsView()
            } label: {
                SettingsRowLabel("My Requests", value: requests.loaded ? requests.book.list.count.formatted() : nil)
            }
            .accessibilityIdentifier("settings.myRequests")
        }
        .task { await requests.load(using: appState) }
    }

    // MARK: Video

    /// «Video Quality», and «Data Saver» under it: this Apple TV's switch (not the profile's) that plays video at
    /// 480p on a slow link. The quality choice is kept while it is on (the row says it is overridden) and applies
    /// again when it is off.
    private var videoSection: some View {
        SettingsSection("Video", footnote: "Video up to 480p (about 2 Mbps) — for slow Wi-Fi on the road") {
            NavigationLink {
                SettingsChoiceView(
                    title: "Video Quality",
                    footnote: dataSaver ? "Data Saver is on: video plays at 480p. Your choice applies again when it is off." : nil,
                    options: VideoQuality.allCases.map { SettingsOption(value: $0, title: $0.displayName) },
                    selection: $quality
                )
            } label: {
                SettingsRowLabel(
                    "Video Quality",
                    value: dataSaver ? String(localized: "\(DataSaver.quality.displayName) · Data Saver", bundle: .localized) : quality.displayName
                )
            }

            Button {
                dataSaver.toggle()
            } label: {
                SettingsRowLabel(
                    "Data Saver",
                    value: dataSaver ? String(localized: "On", bundle: .localized) : String(localized: "Off", bundle: .localized),
                    symbol: nil
                )
            }
            .accessibilityIdentifier("settings.dataSaver")
        }
    }

    // MARK: Playback

    private var playbackSection: some View {
        SettingsSection("Playback") {
            NavigationLink {
                SettingsChoiceView(
                    title: "Audio Language",
                    options: [SettingsOption(value: String?.none, title: String(localized: "Automatic", bundle: .localized))]
                        + Self.mediaLanguages.map { SettingsOption<String?>(value: $0, title: languageName($0)) },
                    selection: $audioLanguage
                )
            } label: {
                SettingsRowLabel("Audio Language", value: audioLanguage.map(languageName) ?? String(localized: "Automatic", bundle: .localized))
            }

            NavigationLink {
                SettingsChoiceView(
                    title: "Subtitles",
                    options: [SettingsOption(value: String?.none, title: String(localized: "Off", bundle: .localized))]
                        + Self.mediaLanguages.map { SettingsOption<String?>(value: $0, title: languageName($0)) },
                    selection: $subtitleLanguage
                )
            } label: {
                SettingsRowLabel("Subtitles", value: subtitleLanguage.map(languageName) ?? String(localized: "Off", bundle: .localized))
            }

            Button {
                autoplayNext.toggle()
            } label: {
                SettingsRowLabel(
                    "Autoplay Next Episode",
                    value: autoplayNext ? String(localized: "On", bundle: .localized) : String(localized: "Off", bundle: .localized),
                    symbol: nil
                )
            }
        }
    }

    // MARK: TV

    /// «Избранные каналы первыми» (the web's Мои настройки → Просмотр): kept for the
    /// profile on the server, which orders the channel list so for every device.
    private var tvSection: some View {
        let on = appState.channelPrefs?.favoritesFirst ?? true
        return SettingsSection("TV") {
            Button {
                Task {
                    do {
                        try await appState.setFavoritesFirst(!on)
                    } catch {
                        _ = appState.message(for: error)
                    }
                }
            } label: {
                SettingsRowLabel(
                    "Favorite Channels First",
                    value: on ? String(localized: "On", bundle: .localized) : String(localized: "Off", bundle: .localized),
                    symbol: nil
                )
            }
            .accessibilityIdentifier("settings.favoritesFirst")
        }
    }

    // MARK: This Apple TV

    /// What belongs to this Apple TV, not to the profile: «Спрашивать профиль при запуске» (every
    /// profile may change it), and «Отдельная история на этом устройстве» (`DeviceHistoryView`), whose
    /// row a kid profile does not have (a kid's is an administrator's to change).
    private var deviceSection: some View {
        SettingsSection("This Apple TV") {
            Button {
                appState.askProfileAtLaunch.toggle()
            } label: {
                SettingsRowLabel(
                    "Ask Who's Watching at Launch",
                    value: appState.askProfileAtLaunch ? String(localized: "On", bundle: .localized) : String(localized: "Off", bundle: .localized),
                    symbol: nil
                )
            }
            .accessibilityIdentifier("settings.askProfileAtLaunch")

            if !user.isKid {
                NavigationLink {
                    DeviceHistoryView(current: user.deviceHistory)
                } label: {
                    SettingsRowLabel(
                        "Separate History",
                        value: user.deviceHistory?.name ?? String(localized: "Off", bundle: .localized)
                    )
                }
            }
        }
    }

    // MARK: Language

    /// «Язык интерфейса»: kept for the profile on the server, so every device of the
    /// profile shows the same language. "Automatic" follows the profile's audio
    /// languages, then the household's.
    private var languageSection: some View {
        SettingsSection("Language") {
            NavigationLink {
                SettingsChoiceView(
                    title: "Interface Language",
                    footnote: "Also the language the server uses for titles, channels and descriptions.",
                    options: ["", "ru", "en"].map { SettingsOption(value: $0, title: interfaceTitle($0)) },
                    selection: Binding(
                        get: { appState.interfaceLanguage?.language ?? "" },
                        set: { choice in Task { try? await appState.setInterfaceLanguage(choice) } }
                    )
                )
            } label: {
                SettingsRowLabel("Interface Language", value: interfaceTitle(appState.interfaceLanguage?.language ?? ""))
            }
        }
    }

    private func interfaceTitle(_ code: String) -> String {
        switch code {
        case "ru": return "Русский"
        case "en": return "English"
        default: return String(localized: "Automatic", bundle: .localized)
        }
    }

    // MARK: About

    private var aboutSection: some View {
        SettingsSection("About This App") {
            SettingsInfoRow(title: "Antresol for Apple TV", value: Self.appVersion)
            NavigationLink {
                AcknowledgementsView()
            } label: {
                SettingsRowLabel("Acknowledgements")
            }
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }

    private func languageName(_ code: String) -> String {
        let name = locale.localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }
}

/// A titled group of rows, with an optional note underneath (Settings, and the servers
/// found on the network on the server screen).
struct SettingsSection<Content: View>: View {
    let title: LocalizedStringKey
    let footnote: LocalizedStringKey?
    @ViewBuilder let content: () -> Content

    init(_ title: LocalizedStringKey, footnote: LocalizedStringKey? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.footnote = footnote
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(Theme.Typography.eyebrow)
                .tracking(2)
                .textCase(.uppercase)
                .foregroundStyle(Theme.Colors.label3)
                .padding(.leading, 8)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 14) {
                content()
            }
            .buttonStyle(SettingsRowButtonStyle())
            if let footnote {
                Text(footnote)
                    .font(Theme.Typography.cardMeta)
                    .foregroundStyle(Theme.Colors.label3)
                    .padding(.leading, 8)
            }
        }
    }
}
