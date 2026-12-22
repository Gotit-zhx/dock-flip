import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// Unified dynamic loader for private `SkyLight.framework` and `ApplicationServices.framework` C symbols.
package struct SkyLightBridge: @unchecked Sendable {
    package typealias AXUIElementGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    package typealias AXUIElementCreateWithRemoteTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    package typealias MainConnectionIDFn = @convention(c) () -> Int32
    package typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    package typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    package typealias GetActiveSpaceFn = @convention(c) (Int32) -> UInt64
    package typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    package typealias SetFrontProcessWithOptionsFn =
        @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    package typealias PostEventRecordToFn =
        @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    package typealias FindWindowAndOwnerFn =
        @convention(c) (
            Int32, Int32, Int32, Int32,
            UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<CGPoint>,
            UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>
        ) -> CGError
    package typealias GetWindowOwnerFn = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<Int32>) -> CGError
    package typealias ConnectionGetPIDFn = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> CGError
    package typealias GetWindowLevelFn = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<Int32>) -> CGError
    package typealias GetSymbolicHotKeyFn =
        @convention(c) (
            Int32,
            UnsafeMutablePointer<UInt16>?,
            UnsafeMutablePointer<UInt16>?,
            UnsafeMutablePointer<UInt32>?
        ) -> Int32
    package typealias IsSymbolicHotKeyEnabledFn = @convention(c) (Int32) -> Bool

    package let axGetWindow: AXUIElementGetWindowFn?
    package let axCreateWithRemoteToken: AXUIElementCreateWithRemoteTokenFn?
    package let mainConnectionID: MainConnectionIDFn?
    package let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn?
    package let copySpacesForWindows: CopySpacesForWindowsFn?
    package let getActiveSpace: GetActiveSpaceFn?
    package let getProcessForPID: GetProcessForPIDFn?
    package let setFrontProcessWithOptions: SetFrontProcessWithOptionsFn?
    package let postEventRecordTo: PostEventRecordToFn?
    package let findWindowAndOwner: FindWindowAndOwnerFn?
    package let getWindowOwner: GetWindowOwnerFn?
    package let connectionGetPID: ConnectionGetPIDFn?
    package let getWindowLevel: GetWindowLevelFn?
    package let getSymbolicHotKey: GetSymbolicHotKeyFn?
    package let isSymbolicHotKeyEnabled: IsSymbolicHotKeyEnabledFn?

    package static let shared: SkyLightBridge = load()

    private static func load() -> SkyLightBridge {
        let appServicesPath = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
        let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        let appServices = dlopen(appServicesPath, RTLD_LAZY)
        if appServices == nil {
            Log.skylight.error("Failed to dlopen ApplicationServices framework")
        }
        let skyLight = dlopen(skyLightPath, RTLD_LAZY)
        if skyLight == nil {
            Log.skylight.error("Failed to dlopen SkyLight framework")
        }

        func resolve<T>(_ handle: UnsafeMutableRawPointer?, _ names: [String], as type: T.Type) -> T? {
            guard let handle else { return nil }
            for name in names {
                if let sym = dlsym(handle, name) {
                    return unsafeBitCast(sym, to: type)
                }
            }
            Log.skylight.warning("Unavailable dynamic symbol(s): \(names.joined(separator: ", "), privacy: .public)")
            return nil
        }

        return SkyLightBridge(
            axGetWindow: resolve(appServices, ["_AXUIElementGetWindow"], as: AXUIElementGetWindowFn.self),
            axCreateWithRemoteToken: resolve(
                appServices,
                ["_AXUIElementCreateWithRemoteToken"],
                as: AXUIElementCreateWithRemoteTokenFn.self
            ),
            mainConnectionID: resolve(
                skyLight, ["SLSMainConnectionID", "CGSMainConnectionID"], as: MainConnectionIDFn.self),
            copyManagedDisplaySpaces: resolve(
                skyLight,
                ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"],
                as: CopyManagedDisplaySpacesFn.self
            ),
            copySpacesForWindows: resolve(
                skyLight,
                ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"],
                as: CopySpacesForWindowsFn.self
            ),
            getActiveSpace: resolve(skyLight, ["SLSGetActiveSpace", "CGSGetActiveSpace"], as: GetActiveSpaceFn.self),
            getProcessForPID: resolve(appServices, ["GetProcessForPID"], as: GetProcessForPIDFn.self),
            setFrontProcessWithOptions: resolve(
                skyLight,
                ["_SLPSSetFrontProcessWithOptions"],
                as: SetFrontProcessWithOptionsFn.self
            ),
            postEventRecordTo: resolve(skyLight, ["SLPSPostEventRecordTo"], as: PostEventRecordToFn.self),
            findWindowAndOwner: resolve(
                skyLight,
                ["SLSFindWindowAndOwner", "CGSFindWindowAndOwner"],
                as: FindWindowAndOwnerFn.self
            ),
            getWindowOwner: resolve(skyLight, ["SLSGetWindowOwner", "CGSGetWindowOwner"], as: GetWindowOwnerFn.self),
            connectionGetPID: resolve(
                skyLight,
                ["SLSConnectionGetPID", "CGSConnectionGetPID"],
                as: ConnectionGetPIDFn.self
            ),
            getWindowLevel: resolve(skyLight, ["SLSGetWindowLevel", "CGSGetWindowLevel"], as: GetWindowLevelFn.self),
            getSymbolicHotKey: resolve(skyLight, ["CGSGetSymbolicHotKeyValue"], as: GetSymbolicHotKeyFn.self),
            isSymbolicHotKeyEnabled: resolve(
                skyLight, ["CGSIsSymbolicHotKeyEnabled"], as: IsSymbolicHotKeyEnabledFn.self)
        )
    }
}
