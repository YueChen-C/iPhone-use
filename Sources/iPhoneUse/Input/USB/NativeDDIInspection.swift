import Darwin
import Foundation

/// Apple-installed, version-pinned adapter. Inspection remains read-only;
/// transaction mutations use the same exact-device binding in a local CLI.
enum NativeDDIInspection {
    /// Private MobileDevice framework versions whose ABI was independently
    /// verified for mounted-image inspection. macOS 26 shipped `1827.100.17.100.1`;
    /// macOS 27.0 ships `1860.2.5.100.2` (same subscribe, connect, pairing,
    /// `AMDeviceCopyValue` and mounted-image reply shapes). Any other version
    /// still fails closed instead of guessing at an unverified private ABI.
    static let supportedFrameworkVersions: Set<String> = [
        "1827.100.17.100.1",
        "1860.2.5.100.2",
    ]
    /// Mutation (mount/unmount) ABI. macOS 26 `1827.100.17.100.1` was verified
    /// earlier. macOS 27 `1860.2.5.100.2` was hardware-verified on 2026-12-11 with
    /// a full replace of the personalized image: unmount the auto-mounted
    /// 27A9275 / 651.13.5, mount the pinned 27B52 / 651.32, independent readback,
    /// HID readiness, and a second run reporting `alreadyInstalled`.
    static let supportedMutationFrameworkVersions: Set<String> = [
        "1827.100.17.100.1",
        "1860.2.5.100.2",
    ]
    /// Version this build records as its compatibility baseline. Reports carry
    /// the installed version; transactions accept any listed version.
    static let frameworkVersion = "1860.2.5.100.2"
    static let frameworkPath = "/Library/Apple/System/Library/PrivateFrameworks/MobileDevice.framework"
    struct MountedImage: Codable, Equatable {
        let mountPath: String
        let isMounted: Bool
        let imageType: String
        let build: String?
        let version: String?
        let imageSignature: String?
    }
    /// Read-only identity of one attached USB iOS device. No pairing, input or
    /// image mutation is performed by enumeration.
    struct AttachedDevice: Codable, Equatable {
        let udid: String
        let productType: String?
        let productVersion: String?
        let productBuild: String?
    }
    struct ProductVersionReport: Encodable {
        let physicalID: String
        let productVersion: String
        let inputSent = false
        let deviceMutation = false
    }
    struct Report: Encodable {
        let physicalID: String
        let productType: String
        let productVersion: String
        let productBuild: String
        let mountedImages: [MountedImage]
        let frameworkVersion: String
        let inputSent = false
        let deviceMutation = false
        let externalTool = false
    }

    /// Canonical full USB UDID (`40` uppercase hex, or `8-16` uppercase
    /// hyphenated), or nil. The compact `24`-hex USB serial is accepted because
    /// it is exactly the same digits as an `8-16` UDID without its separator.
    static func canonicalUDID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 64 else { return nil }
        let bytes = Array(trimmed.utf8)
        func hex(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte) }
        if bytes.count == 40, bytes.allSatisfy(hex) { return trimmed.uppercased() }
        if bytes.count == 25, bytes[8] == 45, bytes.enumerated().allSatisfy({ $0.offset == 8 || hex($0.element) }) {
            return trimmed.uppercased()
        }
        if bytes.count == 24, bytes.allSatisfy(hex) {
            var dashed = trimmed.uppercased()
            dashed.insert("-", at: dashed.index(dashed.startIndex, offsetBy: 8))
            return dashed
        }
        return nil
    }

    /// Case-insensitive comparison of two canonical identities.
    static func sameIdentity(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs.compare(rhs, options: .caseInsensitive) == .orderedSame
    }

    static func validateIdentity(_ value: String) throws {
        guard canonicalUDID(value) != nil else {
            throw DDIManagementError("DDI inspection requires a full USB UDID, never a device name, prefix or CoreDevice UUID")
        }
    }

    static func validateFramework() throws {
        #if !arch(arm64)
        throw DDIManagementError("Native DDI ABI has only been verified on arm64")
        #else
        guard let version = Bundle(path: frameworkPath)?.infoDictionary?["CFBundleVersion"] as? String,
              supportedFrameworkVersions.contains(version) else {
            let installed = Bundle(path: frameworkPath)?.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
            throw DDIManagementError("Native DDI ABI is not verified for installed MobileDevice\(installed)")
        }
        #endif
    }

    static func validateMutationFramework() throws {
        try validateFramework()
        guard let version = installedFrameworkVersion(),
              supportedMutationFrameworkVersions.contains(version) else {
            let installed = installedFrameworkVersion() ?? "unknown"
            throw DDIManagementError(
                "Native DDI mount/unmount ABI is not verified for installed MobileDevice\(installed); "
                    + "read-only inspection remains available")
        }
    }

    static func installedFrameworkVersion() -> String? {
        Bundle(path: frameworkPath)?.infoDictionary?["CFBundleVersion"] as? String
    }

    private typealias DeviceCall = @convention(c) (UnsafeRawPointer) -> Int32
    private static func symbol<Function>(_ library: UnsafeMutableRawPointer, _ name: String, _: Function.Type) throws -> Function {
        guard let address = dlsym(library, name) else { throw DDIManagementError("Missing native DDI symbol: \(name)") }
        return unsafeBitCast(address, to: Function.self)
    }

    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    private typealias Subscribe = @convention(c) (Callback, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    private typealias Unsubscribe = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias List = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Identifier = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFString>?
    private typealias CopyValue = @convention(c) (UnsafeRawPointer, CFString?, CFString?) -> Unmanaged<CFTypeRef>?
    private typealias Mounted = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<Int32>) -> Unmanaged<CFTypeRef>?

    static func inspect(physicalID: String) throws -> Report {
        try withDevice(physicalID: physicalID) { _, _, report in report }
    }

    static func productVersion(physicalID: String) throws -> ProductVersionReport {
        try withTrustedUSBDevice(physicalID: physicalID, read: { value in try value("ProductVersion") }) {
            _, _, udid, version in ProductVersionReport(physicalID: udid, productVersion: version)
        }
    }

    static func withDevice<T>(physicalID: String, _ body: (UnsafeMutableRawPointer, UnsafeRawPointer, Report) throws -> T) throws -> T {
        try validateFramework()
        let installedFrameworkVersion = installedFrameworkVersion() ?? "unknown"
        return try withTrustedUSBDevice(physicalID: physicalID, read: { value in
            try (value("ProductType"), value("ProductVersion"), value("BuildVersion"))
        }) { library, device, udid, metadata in
            let (product, version, build) = metadata
            let mounted = try symbol(library, "AMDeviceCopyMountedDevicesList", Mounted.self)
            var code: Int32 = 0
            let object = mounted(device, &code)?.takeRetainedValue()
            try check(code, "DDI mounted image inspection")
            let images = try mountedImages(object)
            let report = Report(physicalID: udid, productType: product, productVersion: version,
                                productBuild: build, mountedImages: images, frameworkVersion: installedFrameworkVersion)
            return try body(library, device, report)
        }
    }

    private static func check(_ code: Int32, _ action: String) throws {
        guard code == 0 else { throw DDIManagementError("\(action): 0x\(String(UInt32(bitPattern: code), radix: 16))") }
    }

    // Basic metadata is read in a bounded child using an already trusted USB
    // session. The caller can inspect mounted images after that session closes.
    private static func withTrustedUSBDevice<Values, T>(
        physicalID: String, read: ((String) throws -> String) throws -> Values,
        _ body: (UnsafeMutableRawPointer, UnsafeRawPointer, String, Values) throws -> T
    ) throws -> T {
        guard let canonicalID = canonicalUDID(physicalID) else {
            throw DDIManagementError("USB metadata requires a full USB UDID")
        }
        #if !arch(arm64)
        throw DDIManagementError("Native USB metadata ABI has only been verified on arm64")
        #else
        guard let library = dlopen(frameworkPath + "/MobileDevice", RTLD_NOW | RTLD_LOCAL) else {
            throw DDIManagementError("Apple MobileDevice framework unavailable")
        }
        defer { dlclose(library) }
        let subscribe = try symbol(library, "AMDeviceNotificationSubscribe", Subscribe.self)
        let unsubscribe = try symbol(library, "AMDeviceNotificationUnsubscribe", Unsubscribe.self)
        let list = try symbol(library, "AMDCreateDeviceList", List.self)
        let identifier = try symbol(library, "AMDeviceCopyDeviceIdentifier", Identifier.self)
        let interface = try symbol(library, "AMDeviceGetInterfaceType", DeviceCall.self)
        let connect = try symbol(library, "AMDeviceConnect", DeviceCall.self)
        let disconnect = try symbol(library, "AMDeviceDisconnect", DeviceCall.self)
        let paired = try symbol(library, "AMDeviceIsPaired", DeviceCall.self)
        let validate = try symbol(library, "AMDeviceValidatePairing", DeviceCall.self)
        let start = try symbol(library, "AMDeviceStartSession", DeviceCall.self)
        let stop = try symbol(library, "AMDeviceStopSession", DeviceCall.self)
        let copyValue = try symbol(library, "AMDeviceCopyValue", CopyValue.self)
        var subscription: UnsafeMutableRawPointer?
        try check(subscribe({ _, _ in }, 0, 0, nil, &subscription), "DDI USB discovery")
        defer { if let subscription { _ = unsubscribe(subscription) } }
        CFRunLoopRunInMode(.defaultMode, 1, false)
        guard let devices = list()?.takeRetainedValue() else { throw DDIManagementError("DDI device list unavailable") }
        return try withExtendedLifetime(devices) {
            var matches: [UnsafeRawPointer] = []
            for index in 0..<CFArrayGetCount(devices) {
                if let device = CFArrayGetValueAtIndex(devices, index), interface(device) == 1,
                   sameIdentity(identifier(device)?.takeRetainedValue() as String?, canonicalID) { matches.append(device) }
            }
            guard matches.count == 1, let device = matches.first else {
                throw DDIManagementError("Exact USB device absent or ambiguous; no fallback")
            }
            try check(connect(device), "DDI identity connect")
            var connected = true
            defer { if connected { _ = disconnect(device) } }
            guard sameIdentity(identifier(device)?.takeRetainedValue() as String?, canonicalID), paired(device) == 1 else {
                throw DDIManagementError("DDI requires an already trusted, exact USB device; pairing refused")
            }
            try check(validate(device), "DDI validate existing pairing")
            try check(start(device), "DDI start existing session")
            var sessionOpen = true
            defer { if sessionOpen { _ = stop(device) } }
            func value(_ key: String) throws -> String {
                guard let result = copyValue(device, nil, key as CFString)?.takeRetainedValue() as? String, !result.isEmpty else {
                    throw DDIManagementError("DDI device metadata unavailable: \(key)")
                }
                return result
            }
            let metadata = try read(value)
            try check(stop(device), "DDI stop inspection session"); sessionOpen = false
            try check(disconnect(device), "DDI disconnect inspection session"); connected = false
            return try body(library, device, canonicalID, metadata)
        }
        #endif
    }

    /// Read-only enumeration of attached USB iOS devices for physical identity
    /// resolution. No subscription, session, pairing, input or image mutation.
    static func attachedDevices() throws -> [AttachedDevice] {
        #if !arch(arm64)
        throw DDIManagementError("Native DDI ABI has only been verified on arm64")
        #else
        guard let library = dlopen(frameworkPath + "/MobileDevice", RTLD_NOW | RTLD_LOCAL) else {
            throw DDIManagementError("Apple MobileDevice framework unavailable")
        }
        defer { dlclose(library) }
        let list = try symbol(library, "AMDCreateDeviceList", List.self)
        let identifier = try symbol(library, "AMDeviceCopyDeviceIdentifier", Identifier.self)
        let interface = try symbol(library, "AMDeviceGetInterfaceType", DeviceCall.self)
        guard let devices = list()?.takeRetainedValue() else { throw DDIManagementError("DDI device list unavailable") }
        var result: [AttachedDevice] = []
        var seen = Set<String>()
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index),
                  interface(device) == 1,
                  let raw = identifier(device)?.takeRetainedValue() as String?,
                  let udid = canonicalUDID(raw),
                  seen.insert(udid).inserted
            else { continue }
            result.append(AttachedDevice(udid: udid, productType: nil, productVersion: nil, productBuild: nil))
        }
        return result.sorted { $0.udid < $1.udid }
        #endif
    }

    static func mountedImages(_ object: Any?) throws -> [MountedImage] {
        guard let entries = object as? [[String: Any]], entries.count <= 32 else {
            throw DDIManagementError("DDI mounted-image reply is invalid")
        }
        return try entries.map { entry in
            guard let path = entry["MountPath"] as? String,
                  let mounted = entry["IsMounted"] as? NSNumber, CFGetTypeID(mounted) == CFBooleanGetTypeID(),
                  let type = entry["DiskImageType"] as? String else {
                throw DDIManagementError("DDI mounted-image metadata is incomplete")
            }
            let metadata = entry["PersonalizedImageVersionInfo"] as? [String: Any]
            return MountedImage(mountPath: path, isMounted: mounted.boolValue, imageType: type,
                                build: metadata?["ProductBuildVersion"] as? String,
                                version: entry["PersonalizedImageVersion"] as? String,
                                imageSignature: (entry["ImageSignature"] as? Data)?.base64EncodedString())
        }
    }
}
