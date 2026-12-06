// System.swift: the system's own levels for the bar's strip (SystemStrip.swift), as LyricsBar reads and sets them:
// the output volume and mute (Core Audio, the default output device), the display's brightness (DisplayServices,
// private) and the keyboard backlight (CoreBrightness, private, what Control Center uses). None needs a permission.
// The private calls are looked up by name at run time: where one is missing its control does nothing (brightness)
// or isn't offered (the keyboard light). Listed in docs/seam.md.
import AppKit
import CoreAudio
import AudioToolbox

enum Sys {
    private static let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private typealias GetB = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetB = @convention(c) (UInt32, Float) -> Int32

    /// The display the strip's brightness is for: the built-in one (the Touch Bar's own Mac), also while an external
    /// display is the main one; the main display only when the built-in one is off (the lid closed).
    static var display: CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return CGMainDisplayID() }
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }
    /// The dimmest the strip sets the display: at 0 the built-in display goes black, and with it the way back up.
    static let minBrightness: Float = 0.05
    static var brightness: Float {
        get {
            #if GOOB_DEBUG_HOOKS
            if debugDry { return debugSent ?? 0.5 }
            #endif
            var b: Float = 0.5
            if let f = dlsym(ds, "DisplayServicesGetBrightness") { _ = unsafeBitCast(f, to: GetB.self)(display, &b) }
            return b
        }
        set {
            let v = max(minBrightness, min(1, newValue.isFinite ? newValue : 1))
            #if GOOB_DEBUG_HOOKS
            if debugDry { debugSent = v; return }
            #endif
            if let f = dlsym(ds, "DisplayServicesSetBrightness") {
                _ = unsafeBitCast(f, to: SetB.self)(display, v)
            }
        }
    }
    #if GOOB_DEBUG_HOOKS
    /// `brightdry on`: what the strip would set the display to is kept here instead of being set (the checks).
    static var debugDry = false
    static var debugSent: Float?
    #endif

    private static var outputDevice: AudioObjectID {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }
    private static func addr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    static var volume: Float {
        get {
            var v: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
            var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            AudioObjectGetPropertyData(outputDevice, &a, 0, nil, &size, &v)
            return v
        }
        set {
            var v = Float32(max(0, min(1, newValue)))
            var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            AudioObjectSetPropertyData(outputDevice, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
            if v > 0 && muted { muted = false }
        }
    }
    static var muted: Bool {
        get {
            var m: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
            var a = addr(kAudioDevicePropertyMute)
            AudioObjectGetPropertyData(outputDevice, &a, 0, nil, &size, &m)
            return m != 0
        }
        set {
            var m: UInt32 = newValue ? 1 : 0
            var a = addr(kAudioDevicePropertyMute)
            AudioObjectSetPropertyData(outputDevice, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
        }
    }
    static var volumeSymbol: String {
        let v = volume
        if muted || v == 0 { return "speaker.slash.fill" }
        return v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

enum KeyboardLight {
    private static let client: NSObject? = {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        return (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
    }()
    private static let id: UInt64? = {
        guard let c = client, c.responds(to: NSSelectorFromString("copyKeyboardBacklightIDs")),
              let a = c.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?.takeRetainedValue() as? [NSNumber]
        else { return nil }
        return a.first?.uint64Value
    }()
    static var available: Bool { id != nil }
    static var level: Float {
        get {
            guard let c = client, let k = id, let m = c.method(for: NSSelectorFromString("brightnessForKeyboard:")) else { return 0 }
            typealias F = @convention(c) (AnyObject, Selector, UInt64) -> Float
            return unsafeBitCast(m, to: F.self)(c, NSSelectorFromString("brightnessForKeyboard:"), k)
        }
        set {
            guard let c = client, let k = id, let m = c.method(for: NSSelectorFromString("setBrightness:forKeyboard:")) else { return }
            typealias F = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
            _ = unsafeBitCast(m, to: F.self)(c, NSSelectorFromString("setBrightness:forKeyboard:"), max(0, min(1, newValue)), k)
        }
    }
}
