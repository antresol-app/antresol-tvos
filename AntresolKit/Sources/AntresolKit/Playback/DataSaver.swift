import Foundation

/// «Экономия трафика» (Data Saver): a per-device switch for a slow link (a hotel's Wi-Fi). On, every
/// video the app asks the server for plays at 480p, about 2 Mbit/s (the server's `480` preset): whatever
/// «Качество» says, and whatever the file's own probed bitrate is (a file whose bitrate is unknown has no
/// cap of its own, so the play caps carry one too). The saved «Качество» choice is kept as it was and
/// applies again when the switch goes off.
public enum DataSaver {
    /// The device's switch (`UserDefaults`, default off), next to `player.quality`.
    public static let key = "player.dataSaver"
    /// The server's quality preset the saver plays at.
    public static let quality: VideoQuality = .p480
    /// The caps sent along with it: 480 lines, 2 Mbit/s.
    public static let maxHeight = 480
    public static let maxBitrate = 2_000_000

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    /// What a play request sends in place of `selected` (nil is «Авто», which sends none): with the saver on,
    /// the 480p preset whatever the pick was; off, the pick as it is.
    public static func effectiveQuality(_ selected: VideoQuality?, on: Bool) -> VideoQuality? {
        on ? quality : selected
    }

    /// The same for a live channel's `q` and the read of what it applies, which always take one («Авто» too).
    public static func effectiveLiveQuality(_ selected: VideoQuality, on: Bool) -> VideoQuality {
        on ? quality : selected
    }

    /// The play caps with the saver's: no taller than 480 lines, no faster than 2 Mbit/s. A cap the caps
    /// already had stays when it is lower; `maxBitrate` 0 (or none) means no cap, so it becomes the saver's.
    /// Off: as they are.
    public static func caps(_ caps: DeviceCaps, on: Bool) -> DeviceCaps {
        guard on else { return caps }
        var capped = caps
        capped.maxHeight = lowest(caps.maxHeight, maxHeight)
        capped.maxBitrate = lowest(caps.maxBitrate, maxBitrate)
        return capped
    }

    /// The tallest picture an addon is told to stay within (`WayRunRequest.maxHeight`): the device's own,
    /// and with the saver on no taller than 480 lines.
    public static func height(_ height: Int, on: Bool) -> Int {
        on ? min(height, maxHeight) : height
    }

    private static func lowest(_ existing: Int?, _ cap: Int) -> Int {
        guard let existing, existing > 0 else { return cap }
        return min(existing, cap)
    }
}
