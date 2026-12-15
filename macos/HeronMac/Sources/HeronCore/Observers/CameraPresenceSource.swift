import AVFoundation
import Foundation
import Vision

/// The Mac's camera, read for faces only (agent-link.md §5). The lowest preset, one frame at a time through
/// `VNDetectFaceRectanglesRequest`, and the frame is released as soon as it has been counted: nothing here keeps a
/// pixel or writes one.
///
/// Creating one touches nothing. The camera opens in `start`, and only if the owner has already allowed it: asking is
/// the Settings switch's job (`SystemAgentLinkPermissions`), never a side effect of watching.
public final class CameraPresenceSource: NSObject, PresenceSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.heron.presence.camera")
    private var session: AVCaptureSession?
    private var onFaces: (@Sendable (Int) -> Void)?
    private var interval: TimeInterval = 1
    private var lastSampleAt: TimeInterval = 0

    public override init() { super.init() }

    public func start(framesPerSecond: Double, onFaces: @escaping @Sendable (Int) -> Void) throws {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            throw PresenceSourceError("Heron can't use the camera. Turn it on in System Settings.")
        }
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw PresenceSourceError("This Mac has no camera Heron can use.")
        }
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            session.commitConfiguration()
            throw PresenceSourceError("The camera would not open: \(error.localizedDescription)")
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw PresenceSourceError("The camera would not open.")
        }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        lock.withLock {
            self.session = session
            self.onFaces = onFaces
            interval = 1 / max(framesPerSecond, 0.05)
            lastSampleAt = 0
        }
        // `startRunning` blocks until the camera is up, so it is not run on the caller's thread. A `stop` that came in
        // first has already dropped the session, and then the camera is never started.
        queue.async { [weak self] in
            guard let self, self.lock.withLock({ self.session === session }) else { return }
            session.startRunning()
        }
    }

    public func setRate(framesPerSecond: Double) {
        lock.withLock { interval = 1 / max(framesPerSecond, 0.05) }
    }

    public func stop() {
        let closing = lock.withLock { () -> AVCaptureSession? in
            defer {
                session = nil
                onFaces = nil
            }
            return session
        }
        // Synchronous: when this returns the camera has been told to stop, and no later frame is counted.
        closing?.stopRunning()
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        let handler = lock.withLock { () -> (@Sendable (Int) -> Void)? in
            guard let onFaces, now - lastSampleAt >= interval - 0.05 else { return nil }
            lastSampleAt = now
            return onFaces
        }
        guard let handler, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let request = VNDetectFaceRectanglesRequest()
        let vision = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up, options: [:])
        do { try vision.perform([request]) } catch { return }
        handler((request.results ?? []).count)
    }
}
