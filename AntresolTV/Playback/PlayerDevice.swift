import AVFoundation
import AntresolKit
import CoreMedia
import VideoToolbox

/// What this Apple TV plays, as the server is told with every play request.
enum PlayerDevice {
    /// HEVC and AV1 only where there is a hardware decoder (Apple TV HD has neither and tops
    /// out at 1080p).
    static let caps: DeviceCaps = {
        let hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let av1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        return .appleTV(maxHeight: hevc ? 2160 : 1080, hevc: hevc, av1: av1)
    }()

    /// The tallest picture it shows: what an addon is told to stay within («Экономия трафика»: no taller than 480).
    static var maxHeight: Int { DataSaver.height(caps.maxHeight ?? 1080, on: DataSaver.isOn()) }

    /// What the server is told when a title's offers are asked: the codecs above, the lower of the screen's height
    /// and the «Quality» setting's, whether the display takes HDR now, the Dolby Vision profiles that show right,
    /// and that HEVC plays only in fMP4 (every stream here plays in Apple's `AVPlayer`).
    static var offerCaps: OfferCaps {
        let chosen: Int? = switch PlayerPreferences().quality {
        case .p1080: 1080
        case .p720: 720
        case .p480: 480
        case .auto, .original: nil
        }
        let hdr = AVPlayer.eligibleForHDRPlayback
        return OfferCaps(
            videoCodecs: caps.videoCodecs, maxHeight: min(maxHeight, chosen ?? maxHeight), hdr: hdr,
            dvProfiles: dolbyVisionProfiles(hdr: hdr), hevcTS: false
        )
    }

    /// Profile 5 (no HDR10 base) and 8, where the chip decodes Dolby Vision and the display takes HDR.
    private static func dolbyVisionProfiles(hdr: Bool) -> [Int] {
        guard hdr, VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC) else { return [] }
        return [5, 8].filter { AVURLAsset.isPlayableExtendedMIMEType("video/mp4; codecs=\"dvh1.0\($0).06\"") }
    }
}
