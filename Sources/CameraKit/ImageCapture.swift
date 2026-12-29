import Foundation
import ImageCaptureCore
import Observation

/// Finds cameras on USB with the camera support of macOS.
@MainActor @Observable
public final class CameraBrowser: NSObject {
    public private(set) var cameras: [any Camera] = []
    @ObservationIgnored private let browser = ICDeviceBrowser()

    public override init() {
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue) ?? .camera
    }

    public func start() { browser.start() }
    public func stop() { browser.stop(); cameras = [] }
}

extension CameraBrowser: @preconcurrency ICDeviceBrowserDelegate {
    public func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        // Card readers and sticks appear here as well. They are copied like a card.
        guard let device = device as? ICCameraDevice, device.transportType != ICDeviceTransport.transportTypeMassStorage.rawValue else { return }
        cameras.append(ConnectedCamera(device))
    }
    public func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        cameras.removeAll { ($0 as? ConnectedCamera)?.device === device }
    }
}

@MainActor final class ConnectedCamera: NSObject, Camera {
    let device: ICCameraDevice
    private var onEvent: (@MainActor (CameraEvent) -> Void)?
    private var transaction: UInt32 = 1

    init(_ device: ICCameraDevice) { self.device = device }

    var id: String { device.uuidString ?? String(ObjectIdentifier(device).hashValue) }
    var name: String { device.name ?? "Kamera" }
    var battery: Int? { device.batteryLevelAvailable ? Int(device.batteryLevel) : nil }

    func open(_ onEvent: @escaping @MainActor (CameraEvent) -> Void) {
        self.onEvent = onEvent
        device.delegate = self
        if device.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue) { device.mediaPresentation = .originalAssets }
        device.requestOpenSession()
    }

    func close() {
        onEvent = nil
        device.requestCloseSession()
    }

    func trigger() async throws {
        if device.capabilities.contains(ICDeviceCapability.cameraDeviceCanTakePicture.rawValue) { device.requestTakePicture(); return }
        // Many cameras do not announce that they can, but understand the general command.
        guard device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else { throw CameraError.cannotTrigger }
        transaction += 1
        let command = PTP.command(PTP.initiateCapture, transaction: transaction, [0, 0])
        let answer: Data = try await withCheckedThrowingContinuation { continuation in
            device.requestSendPTPCommand(command, outData: nil) { @Sendable _, response, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: response) }
            }
        }
        guard PTP.code(of: answer) == PTP.ok else { throw CameraError.cannotTrigger }
    }

    private func send(_ event: CameraEvent) { onEvent?(event) }
}

extension ConnectedCamera: @preconcurrency ICCameraDeviceDelegate {
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) { if let error { send(.closed(error)) } }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { send(.closed(error)) }
    func didRemove(_ device: ICDevice) { send(.closed(CameraError.disconnected)) }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { send(.ready) }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { send(.files(items.compactMap { ($0 as? ICCameraFile).map(ConnectedFile.init) })) }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { send(.locked(false)) }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) { send(.locked(true)) }

    // Nothing to do, but the protocol asks for them.
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
}

@MainActor private final class ConnectedFile: CameraFile {
    let file: ICCameraFile
    init(_ file: ICCameraFile) { self.file = file }
    var name: String { file.name ?? "Foto" }

    func download(to folder: URL) async throws -> URL {
        let saved: String = try await withCheckedThrowingContinuation { continuation in
            _ = file.requestDownload(options: [.downloadsDirectoryURL: folder, .overwrite: true]) { @Sendable name, error in
                if let name, error == nil { continuation.resume(returning: name) } else { continuation.resume(throwing: error ?? CameraError.disconnected) }
            }
        }
        return folder.appending(path: (saved as NSString).lastPathComponent)
    }
}
