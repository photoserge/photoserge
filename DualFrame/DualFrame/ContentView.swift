import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraController()
    @Environment(\.scenePhase) private var scenePhase

    /// Keeps text upright when the phone is turned sideways (the screen itself stays in portrait).
    private var textRotation: Angle { .degrees(90 - camera.guideAngle) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session, sourceSize: camera.sourceSize, angle: camera.guideAngle)
                .ignoresSafeArea()

            VStack {
                statusPill
                    .rotationEffect(textRotation)
                    .animation(.easeInOut(duration: 0.25), value: camera.guideAngle)
                    .padding(.top, 8)
                Spacer()
                if let banner = camera.banner {
                    Text(banner)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.green.opacity(0.9), in: Capsule())
                        .foregroundStyle(.white)
                        .rotationEffect(textRotation)
                        .padding(.bottom, 12)
                }
                recordButton
                    .padding(.bottom, 24)
            }
        }
        .statusBarHidden()
        .onAppear { camera.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { camera.stopRecording() }
            if phase == .active { camera.start() }
        }
        .alert("DualFrame", isPresented: Binding(
            get: { camera.alertMessage != nil },
            set: { if !$0 { camera.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(camera.alertMessage ?? "")
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        Group {
            if camera.isRecording {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    Text(timeString(camera.elapsed)).monospacedDigit()
                }
            } else if camera.isSaving {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Saving both videos…")
                }
            } else {
                Text("YouTube + Instagram, one take")
            }
        }
        .font(.headline)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.black.opacity(0.55), in: Capsule())
    }

    private var recordButton: some View {
        Button(action: camera.toggleRecording) {
            ZStack {
                Circle()
                    .stroke(.white, lineWidth: 5)
                    .frame(width: 82, height: 82)
                RoundedRectangle(cornerRadius: camera.isRecording ? 8 : 34)
                    .fill(.red)
                    .frame(width: camera.isRecording ? 34 : 68, height: camera.isRecording ? 34 : 68)
                    .animation(.easeInOut(duration: 0.2), value: camera.isRecording)
            }
        }
        .disabled(!camera.isRunning || camera.isSaving)
        .opacity(camera.isRunning && !camera.isSaving ? 1 : 0.4)
        .accessibilityLabel(camera.isRecording ? "Stop recording" : "Start recording")
    }

    private func timeString(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
