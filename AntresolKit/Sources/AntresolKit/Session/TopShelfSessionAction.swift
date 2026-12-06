/// What the session the Top Shelf extension reads (the shared server, profile and token) does when the app's
/// session phase changes.
///
/// The Top Shelf shows the last signed-in profile's shelf, so it is left alone while nobody is signed in only
/// because the app is still deciding who: starting up, or «Who's watching?» open over a live session (a start with
/// «Спрашивать профиль при запуске», or «Switch Profile»). Picking another profile then replaces it; Cancel
/// publishes the same profile again.
public enum TopShelfSessionAction: Equatable, Sendable {
    /// A profile is signed in: its session and token are shared.
    case publish
    /// Nothing changes: the last profile's shelf stays until a profile is picked.
    case keep
    /// Nobody is signed in and nobody is being asked: the shared session is removed.
    case clear

    /// - Parameters:
    ///   - signedIn: a profile is signed in.
    ///   - launching: the app is restoring the saved session (nothing is known yet).
    ///   - pickerOverSession: «Who's watching?» is open over a live session (`ProfileSwitch`).
    public static func after(signedIn: Bool, launching: Bool, pickerOverSession: Bool) -> TopShelfSessionAction {
        if signedIn { return .publish }
        return launching || pickerOverSession ? .keep : .clear
    }
}
