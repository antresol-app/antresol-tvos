/// «Спрашивать профиль при запуске»: whether the app opens «Who's watching?» over the profile it
/// restored. Only a start of the app asks; coming back from the background never does, and with no
/// restored profile the picker is shown anyway.
public struct LaunchProfilePolicy {
    /// - Parameters:
    ///   - setting: the Settings switch (off by default).
    ///   - coldStart: the app was just started (not brought back from the background).
    ///   - hasProfile: a profile was restored from the saved session.
    public static func asks(setting: Bool, coldStart: Bool, hasProfile: Bool) -> Bool {
        setting && coldStart && hasProfile
    }
}
