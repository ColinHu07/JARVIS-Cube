import MWDATCore
import SceneKit
import SwiftUI

struct StreamView: View {
    @ObservedObject var viewModel: FunnyCubeViewModel
    @ObservedObject var wearablesVM: WearablesViewModel

    var body: some View {
        ZStack {
            Color.black
                .edgesIgnoringSafeArea(.all)

            // Video background from Meta glasses or phone camera
            if let videoFrame = viewModel.currentVideoFrame, viewModel.hasReceivedFirstFrame {
                GeometryReader { geometry in
                    Image(uiImage: videoFrame)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                .edgesIgnoringSafeArea(.all)
            } else {
                ProgressView()
                    .scaleEffect(1.5)
                    .foregroundColor(.white)
            }

            // Transparent SceneKit overlay for holographic cube
            CubeOverlayView(scene: viewModel.cubeController.cubeScene.scene)
                .edgesIgnoringSafeArea(.all)
                .allowsHitTesting(false)

            // Agent UI overlay (transcripts, proposals, results, history).
            // Sits at top, hit-test transparent outside its cards.
            VStack {
                AgentOverlayView(session: viewModel.agentSession, ptt: viewModel.pttController)
                Spacer()
            }
            .padding(.top, 8)

            // Debug telemetry
            DebugOverlayView(info: viewModel.debugInfo, isVisible: viewModel.showDebugOverlay)

            // Bottom controls
            VStack(spacing: 12) {
                Spacer()
                AgentInputBar(session: viewModel.agentSession, ptt: viewModel.pttController)
                ControlsView(viewModel: viewModel)
            }
            .padding(.all, 24)
        }
        .onDisappear {
            Task {
                if viewModel.streamingStatus != .stopped {
                    await viewModel.stopSession()
                }
            }
        }
        .sheet(isPresented: $viewModel.showPhotoPreview) {
            if let photo = viewModel.capturedPhoto {
                PhotoPreviewView(
                    photo: photo,
                    onDismiss: { viewModel.dismissPhotoPreview() }
                )
            }
        }
    }
}

struct ControlsView: View {
    @ObservedObject var viewModel: FunnyCubeViewModel

    var body: some View {
        HStack(spacing: 8) {
            CustomButton(
                title: "Stop streaming",
                style: .destructive,
                isDisabled: false
            ) {
                Task { await viewModel.stopSession() }
            }

            CircleButton(icon: "camera.fill", text: nil) {
                viewModel.capturePhoto()
            }
            .accessibilityIdentifier("capture_photo_button")

            #if DEBUG
                CircleButton(icon: "ladybug.fill", text: nil) {
                    viewModel.toggleDebugOverlay()
                }
            #endif
        }
    }
}
