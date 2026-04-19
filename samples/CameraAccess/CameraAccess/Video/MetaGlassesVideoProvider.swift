import AVFoundation
import MWDATCamera
import MWDATCore

final class MetaGlassesVideoProvider: VideoFrameProvider {
    var onFrame: ((CVPixelBuffer, CMTime, CGImagePropertyOrientation?) -> Void)?

    private(set) var isRunning = false
    let sourceDescription = "Meta Glasses"

    var onStreamStateChange: ((StreamSessionState) -> Void)?
    var onStreamError: ((StreamSessionError) -> Void)?
    var onPhotoCapture: ((Data) -> Void)?

    private let wearables: WearablesInterface
    private var session: StreamSession?
    private var frameToken: AnyListenerToken?
    private var stateToken: AnyListenerToken?
    private var errorToken: AnyListenerToken?
    private var photoToken: AnyListenerToken?

    init(wearables: WearablesInterface) {
        self.wearables = wearables
    }

    func start() async throws {
        let selector = AutoDeviceSelector(wearables: wearables)
        let config = StreamSessionConfig(
            videoCodec: .raw,
            resolution: .low,
            frameRate: 24
        )
        let session = StreamSession(streamSessionConfig: config, deviceSelector: selector)
        self.session = session

        frameToken = session.videoFramePublisher.listen { [weak self] frame in
            guard let self, self.isRunning else { return }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(frame.sampleBuffer) else { return }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(frame.sampleBuffer)
            self.onFrame?(pixelBuffer, timestamp, nil)
        }

        stateToken = session.statePublisher.listen { [weak self] state in
            guard let self else { return }
            switch state {
            case .streaming: self.isRunning = true
            case .stopped: self.isRunning = false
            default: break
            }
            self.onStreamStateChange?(state)
        }

        errorToken = session.errorPublisher.listen { [weak self] error in
            self?.onStreamError?(error)
        }

        photoToken = session.photoDataPublisher.listen { [weak self] photo in
            self?.onPhotoCapture?(photo.data)
        }

        await session.start()
    }

    func stop() {
        isRunning = false

        let ft = frameToken
        let st = stateToken
        let et = errorToken
        let pt = photoToken
        let currentSession = session

        frameToken = nil
        stateToken = nil
        errorToken = nil
        photoToken = nil
        session = nil

        Task {
            await ft?.cancel()
            await st?.cancel()
            await et?.cancel()
            await pt?.cancel()
            await currentSession?.stop()
        }
    }

    func capturePhoto() {
        let currentSession = session
        Task {
            await currentSession?.capturePhoto(format: .jpeg)
        }
    }
}
