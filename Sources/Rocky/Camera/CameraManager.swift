import Foundation
import AVFoundation
import CoreMedia

enum CameraError: Equatable {
    case notAuthorized
    case noCamera
    case inUseByAnotherApp
    case disconnected
    case failed(String)

    var message: String {
        switch self {
        case .notAuthorized: return "Camera access is off. Turn it on in System Settings › Privacy & Security › Camera."
        case .noCamera: return "No camera found. Connect a camera or open your MacBook's lid."
        case .inUseByAnotherApp: return "The camera is being used by another app."
        case .disconnected: return "The camera was disconnected."
        case .failed(let s): return "The camera couldn't start: \(s)"
        }
    }
}

/// Capture-session lifecycle. The session runs ONLY while gesture mode, setup or practice needs it;
/// otherwise it is stopped and the camera indicator light is off (product promise — spec §11).
/// Frames are delivered in memory to `onFrame` on a dedicated queue and never stored.
final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let frameQueue = DispatchQueue(label: "rocky.camera.frames", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "rocky.camera.session")
    private let output = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private var configured = false
    private var observers: [NSObjectProtocol] = []

    /// Called on `frameQueue` for every frame.
    var onFrame: ((CMSampleBuffer) -> Void)?
    /// Called on the main queue.
    var onError: ((CameraError?) -> Void)?
    var onRunningChanged: ((Bool) -> Void)?

    private(set) var isRunning = false

    static var authorization: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }

    static func requestAccess(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { done(ok) } }
    }

    static func availableCameras() -> [AVCaptureDevice] {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        if #available(macOS 14.0, *) { types += [.external, .continuityCamera] }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
    }

    override init() {
        super.init()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: .main) { [weak self] _ in
            self?.onError?(.inUseByAnotherApp)
        })
        observers.append(nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: .main) { [weak self] _ in
            self?.onError?(nil)
        })
        observers.append(nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: .main) { [weak self] n in
            let err = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
            Diagnostics.shared.log("camera", "runtime error \(err?.code ?? 0)")
            self?.onError?(.failed(err?.localizedDescription ?? "unknown error"))
        })
        observers.append(nc.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let dev = n.object as? AVCaptureDevice, dev == self.input?.device else { return }
            Diagnostics.shared.log("camera", "device disconnected")
            self.onError?(.disconnected)
            self.stop()
            self.configured = false
        })
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Starts capture with `preferredUniqueID` if available, else the built-in camera.
    func start(preferredUniqueID: String?) {
        guard Self.authorization == .authorized else {
            DispatchQueue.main.async { self.onError?(.notAuthorized) }
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.configured || (preferredUniqueID != nil && self.input?.device.uniqueID != preferredUniqueID) {
                if let err = self.configure(preferredUniqueID: preferredUniqueID) {
                    DispatchQueue.main.async { self.onError?(err) }
                    return
                }
            }
            if !self.session.isRunning {
                self.session.startRunning()
                Diagnostics.shared.log("camera", "session started (\(self.input?.device.localizedName ?? "?"))")
            }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.isRunning = running
                self.onRunningChanged?(running)
                if running { self.onError?(nil) }
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
                Diagnostics.shared.log("camera", "session stopped — camera off")
            }
            DispatchQueue.main.async {
                self.isRunning = false
                self.onRunningChanged?(false)
            }
        }
    }

    private func configure(preferredUniqueID: String?) -> CameraError? {
        let devices = Self.availableCameras()
        let device = devices.first { $0.uniqueID == preferredUniqueID }
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
            ?? devices.first
        guard let device else { return .noCamera }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let old = input { session.removeInput(old); input = nil }

        // Modest resolution: 640×480 is plenty for hand pose and saves battery (spec §9).
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        else if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }

        do {
            let newInput = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(newInput) else { return .failed("cannot add camera input") }
            session.addInput(newInput)
            input = newInput
        } catch {
            return device.isInUseByAnotherApplication ? .inUseByAnotherApp : .failed(error.localizedDescription)
        }

        // ~30 fps cap.
        do {
            try device.lockForConfiguration()
            let target = CMTime(value: 1, timescale: 30)
            if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameDuration <= target && $0.maxFrameDuration >= target }) {
                device.activeVideoMinFrameDuration = target
                device.activeVideoMaxFrameDuration = target
            }
            device.unlockForConfiguration()
        } catch { /* non-fatal */ }

        if !session.outputs.contains(output) {
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            output.setSampleBufferDelegate(self, queue: frameQueue)
            guard session.canAddOutput(output) else { return .failed("cannot add video output") }
            session.addOutput(output)
        }
        // Deliver un-mirrored frames; the tracker mirrors coordinates to the user's point of view.
        if let conn = output.connection(with: .video), conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = false
        }
        configured = true
        return nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onFrame?(sampleBuffer)
    }
}
