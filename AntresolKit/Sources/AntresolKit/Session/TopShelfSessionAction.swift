/// What the session the Top Shelf extension reads (the shared server, profile and token) does when the app's
/// session phase changes.
///
/// The Top Shelf shows the last signed-in profile's shelf, so it is left alone while nobody signed out: starting
/// up, «Who's watching?» open over a live session (a start with «Спрашивать профиль при запуске», or «Switch
/// Profile»; picking another profile then replaces it, Cancel publishes the same profile again), a server that does
/// not answer, and the server screen opened by «Change Server», which keeps the session until another connects.
public enum TopShelfSessionAction: Equatable, Sendable {
    /// A profile is signed in: its session and token are shared.
    case publish
    /// Nothing changes: the last profile's shelf stays.
    case keep
    /// Signed out, refused or switched away: the shared session is removed.
    case clear

    /// - Parameters:
    ///   - signedIn: a profile is signed in.
    ///   - launching: the app is restoring the saved session (nothing is known yet).
    ///   - pickerOverSession: «Who's watching?» is open over a live session (`ProfileSwitch`).
    ///   - serverUnreachable: the saved server did not answer.
    ///   - changingServer: the server screen is open with somewhere to go back to.
    public static func after(
        signedIn: Bool, launching: Bool, pickerOverSession: Bool,
        serverUnreachable: Bool = false, changingServer: Bool = false
    ) -> TopShelfSessionAction {
        if signedIn { return .publish }
        return launching || pickerOverSession || serverUnreachable || changingServer ? .keep : .clear
    }
}
