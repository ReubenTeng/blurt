import AVFoundation
import AudioToolbox
import BlurtCore
import CoreAudio
import Foundation

public enum MicrophonePermission {
    public static var status: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}

public enum AudioDevices {
    public static func inputDevices() -> [AudioInputDevice] {
        inputDeviceIDs().compactMap { id in
            guard let uid = propertyString(id, kAudioDevicePropertyDeviceUID),
                  let name = propertyString(id, kAudioObjectPropertyName) else { return nil }
            return AudioInputDevice(id: uid, name: name)
        }
    }

    public static var defaultInputUID: String? {
        var address = defaultInputAddress
        var id = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return propertyString(id, kAudioDevicePropertyDeviceUID)
    }

    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static var defaultInputAddress: AudioObjectPropertyAddress {
        address(kAudioHardwarePropertyDefaultInputDevice)
    }

    static func deviceID(for uid: String) -> AudioDeviceID? {
        inputDeviceIDs().first { propertyString($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func inputDeviceIDs() -> [AudioDeviceID] {
        var devices = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &devices, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let stride = MemoryLayout<AudioDeviceID>.stride
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(systemObject, &devices, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.prefix(Int(size) / stride).filter { id in
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
            var streamBytes: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamBytes) == noErr
                && streamBytes > 0
        }
    }

    private static func propertyString(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
