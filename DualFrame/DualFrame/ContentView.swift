import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraController()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showLibrary = false

    /// Keeps text upright when the phone is turned sideways (the screen itself stays in portrait).
    private var textRotation: Angle { .degrees(90 - camera.guideAngle) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session, sourceSize: camera.sourceSize, angle: camera.guideAngle)
                .ignoresSafeArea()

            VStack {
                topBar
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 20)
        }
        .statusBarHidden()
        .onAppear { camera.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { camera.stopRecording() }
            if phase == .active && camera.finishedTake == nil && !showLibrary { camera.start() }
        }
        .fullScreenCover(item: $camera.finishedTake, onDismiss: camera.start) { take in
            EditorView(take: take)
        }
        .sheet(isPresented: $showLibrary, onDismiss: camera.start) {
            LibraryView()
        }
        .onChange(of: camera.finishedTake) { _, take in
            if take != nil { camera.stop() }
        }
        .onChange(of: showLibrary) { _, shown in
            if shown { camera.stop() }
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

    private var topBar: some View {
        HStack {
            Menu {
                Picker("Quality", selection: $camera.quality) {
                    ForEach(RecordingQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
            } label: {
                Text(camera.quality.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .disabled(camera.isRecording)

            Spacer()
            statusPill
                .rotationEffect(textRotation)
                .animation(.easeInOut(duration: 0.25), value: camera.guideAngle)
            Spacer()

            Button(action: camera.switchCamera) {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .disabled(camera.isRecording || camera.isFinishing)
            .accessibilityLabel(camera.position == .front ? "Use back camera" : "Use selfie camera")
        }
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        HStack {
            Button { showLibrary = true } label: {
                Image(systemName: "square.stack")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(camera.isRecording || camera.isFinishing)
            .accessibilityLabel("Your takes")

            Spacer()
            recordButton
            Spacer()
            Color.clear.frame(width: 54, height: 54)
        }
        .padding(.bottom, 24)
    }

    @ViewBuilder
    private var statusPill: some View {
        Group {
            if camera.isRecording {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    Text(timeString(camera.elapsed)).monospacedDigit()
                }
            } else if camera.isFinishing {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Finishing…")
                }
            } else {
                Text(camera.position == .front ? "Walk & talk" : "Back camera")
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
        .disabled(!camera.isRunning || camera.isFinishing)
        .opacity(camera.isRunning && !camera.isFinishing ? 1 : 0.4)
        .accessibilityLabel(camera.isRecording ? "Stop recording" : "Start recording")
    }

    private func timeString(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
