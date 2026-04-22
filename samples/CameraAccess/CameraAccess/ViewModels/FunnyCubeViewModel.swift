import AVFoundation
import Combine
import CoreImage
import MWDATCamera
import MWDATCore
import SwiftUI

struct DebugInfo {
    var activeSource: String = "None"
    var leftHand: Bool = false
    var rightHand: Bool = false
    var pointingRaw: Bool = false
    var pointingEvent: Bool = false
    var indexExt: CGFloat = 0
    var otherMax: CGFloat = 0
    var cubeState: String = "hidden"
    var rhMode: String = "idle"
    var scale: CGFloat = 1.0
    var rotX: Float = 0
    var rotY: Float = 0
    var rotZ: Float = 0

    static let empty = DebugInfo()
}

@MainActor
final class FunnyCubeViewModel: ObservableObject {
    // Video display
    @Published var currentVideoFrame: UIImage?
    @Published var hasReceivedFirstFrame = false

    // Stream lifecycle (same interface as StreamSessionViewModel for view compat)
    @Published var streamingStatus: StreamingStatus = .stopped
    @Published var hasActiveDevice = true
    @Published var showError = false
    @Published var errorMessage = ""

    // Photo capture
    @Published var capturedPhoto: UIImage?
    @Published var showPhotoPreview = false

    // Cube
    @Published var cubeState: CubeState = .hidden
    @Published var debugInfo = DebugInfo.empty
    @Published var showDebugOverlay = false

    var isStreaming: Bool { streamingStatus != .stopped }

    let cubeController: CubeController

    // Agent UI session (transcripts, proposals, results, history) + push-to-talk.
    let agentSession: AgentSessionViewModel
    let pttController: PushToTalkController

    private let coordinator: VideoSourceCoordinator
    private let handTrackingService: HandTrackingService
    private let wearables: WearablesInterface
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var frameCount = 0
    private var metaDeviceAvailable = false
    private var deviceStreamTask: Task<Void, Never>?
    private var didRequestSpeechPermissions = false

    init(wearables: WearablesInterface) {
        self.wearables = wearables
        self.coordinator = VideoSourceCoordinator(wearables: wearables)
        self.handTrackingService = HandTrackingService()
        self.cubeController = CubeController()
        self.agentSession = AgentSessionViewModel()
        self.pttController = PushToTalkController()
        self.pttController.bind(session: self.agentSession)

        setupCallbacks()
        monitorDevices()
    }

    deinit {
        deviceStreamTask?.cancel()
    }

    // MARK: - Public (view‐facing)

    func handleStartStreaming() async {
        streamingStatus = .waiting

        if metaDeviceAvailable {
            await requestMetaPermissionIfNeeded()
        }

        await coordinator.start(preferMeta: metaDeviceAvailable)

        if coordinator.isStreaming {
            if coordinator.activeSourceName != "Meta Glasses" {
                streamingStatus = .streaming
            }
        } else {
            streamingStatus = .stopped
            showErrorMessage("Failed to start any video source")
        }

        // Request mic + speech permissions lazily (first stream start).
        if !didRequestSpeechPermissions {
            didRequestSpeechPermissions = true
            await pttController.ensurePermissions()
        }
    }

    func stopSession() async {
        NSLog("[Session] stopSession — resetting cube + stream + agent")
        coordinator.stop()
        cubeController.resetForNewSession()
        cubeState = .hidden
        streamingStatus = .stopped
        currentVideoFrame = nil
        hasReceivedFirstFrame = false
        frameCount = 0
        // Stop any active recording and clear agent state for a fresh next session.
        pttController.endPress()
        agentSession.resetForNewSession()
        refreshDebugInfo()
    }

    func capturePhoto() {
        coordinator.capturePhoto()
    }

    func dismissPhotoPreview() {
        showPhotoPreview = false
        capturedPhoto = nil
    }

    func dismissError() {
        showError = false
        errorMessage = ""
    }

    func toggleDebugOverlay() {
        showDebugOverlay.toggle()
    }

    // MARK: - Setup

    private func setupCallbacks() {
        coordinator.onFrame = { [weak self] pb, ts, orient in
            self?.handleFrame(pb, timestamp: ts, orientation: orient)
        }

        coordinator.onStreamStateChange = { [weak self] state in
            Task { @MainActor in self?.handleStreamState(state) }
        }

        coordinator.onStreamError = { [weak self] error in
            Task { @MainActor in self?.handleStreamError(error) }
        }

        coordinator.onPhotoCapture = { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                if let img = UIImage(data: data) {
                    self.capturedPhoto = img
                    self.showPhotoPreview = true
                }
            }
        }

        handTrackingService.onResult = { [weak self] result in
            Task { @MainActor in
                self?.cubeController.updateHandTracking(result)
                self?.refreshDebugInfo()
            }
        }

        cubeController.onStateChange = { [weak self] state in
            self?.cubeState = state
            self?.refreshDebugInfo()
        }
    }

    private func monitorDevices() {
        deviceStreamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await devices in self.wearables.devicesStream() {
                self.metaDeviceAvailable = !devices.isEmpty
            }
        }
    }

    // MARK: - Frame pipeline

    private func handleFrame(
        _ pixelBuffer: CVPixelBuffer,
        timestamp: CMTime,
        orientation: CGImagePropertyOrientation?
    ) {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let oriented = orientation.map { ciImage.oriented($0) } ?? ciImage

        if let cg = ciContext.createCGImage(oriented, from: oriented.extent) {
            let ui = UIImage(cgImage: cg)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentVideoFrame = ui
                if !self.hasReceivedFirstFrame { self.hasReceivedFirstFrame = true }
            }
        }

        frameCount += 1
        if frameCount % 2 == 0 {
            handTrackingService.processFrame(pixelBuffer, orientation: orientation ?? .up)
        }
    }

    // MARK: - Stream state

    private func handleStreamState(_ state: StreamSessionState) {
        switch state {
        case .streaming: streamingStatus = .streaming
        case .stopped:
            currentVideoFrame = nil
            streamingStatus = .stopped
        case .waitingForDevice, .starting, .stopping, .paused:
            streamingStatus = .waiting
        }
    }

    private func handleStreamError(_ error: StreamSessionError) {
        let msg: String
        switch error {
        case .deviceNotFound: msg = "Device not found"
        case .deviceNotConnected: msg = "Device disconnected"
        case .permissionDenied: msg = "Camera permission denied"
        case .timeout: msg = "Connection timed out"
        case .videoStreamingError: msg = "Streaming error"
        case .hingesClosed: msg = "Glasses hinges closed"
        case .thermalCritical: msg = "Device overheating"
        case .internalError: msg = "Internal error"
        @unknown default: msg = "Unknown error"
        }
        if msg != errorMessage { showErrorMessage(msg) }
    }

    // MARK: - Permissions

    private func requestMetaPermissionIfNeeded() async {
        do {
            let status = try await wearables.checkPermissionStatus(.camera)
            if status == .granted { return }
            _ = try await wearables.requestPermission(.camera)
        } catch {
            // Non-fatal — coordinator will fall back to phone camera
        }
    }

    // MARK: - Helpers

    private func showErrorMessage(_ message: String) {
        errorMessage = message
        showError = true
    }

    private func refreshDebugInfo() {
        debugInfo = DebugInfo(
            activeSource: coordinator.activeSourceName,
            leftHand: cubeController.leftHandDetected,
            rightHand: cubeController.rightHandDetected,
            pointingRaw: handTrackingService.lastPointingRaw,
            pointingEvent: cubeController.pointingDetected,
            indexExt: handTrackingService.lastIndexExt,
            otherMax: handTrackingService.lastOtherMax,
            cubeState: cubeState.rawValue,
            rhMode: cubeController.rightHandModeStr,
            scale: cubeController.currentCubeScale,
            rotX: cubeController.currentRotation.x,
            rotY: cubeController.currentRotation.y,
            rotZ: cubeController.currentRotation.z
        )
    }
}
