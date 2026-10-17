import AVFoundation
import SwiftUI
import UIKit

/// Live camera picture with the YouTube and Instagram frames drawn on top.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let sourceSize: CGSize
    let angle: CGFloat

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.sourceSize = sourceSize
        view.angle = angle
        // Also re-applies the preview rotation once the camera connection exists.
        view.setNeedsLayout()
    }
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    var sourceSize = CGSize(width: 4032, height: 3024) {
        didSet { if sourceSize != oldValue { setNeedsLayout() } }
    }
    var angle: CGFloat = 90 {
        didSet { if angle != oldValue { setNeedsLayout() } }
    }

    private let longSideGuide = GuideView()
    private let shortSideGuide = GuideView()

    private static let youtubeColor = UIColor(red: 1, green: 0.2, blue: 0.2, alpha: 1)
    private static let instagramColor = UIColor(red: 0.85, green: 0.35, blue: 1, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addSubview(longSideGuide)
        addSubview(shortSideGuide)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The app screen is locked to portrait, so the preview always shows the sensor turned 90 degrees.
        if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }

        let shownImage = AVMakeRect(aspectRatio: CGSize(width: sourceSize.height, height: sourceSize.width), insideRect: bounds)
        let longBand = min(1, (sourceSize.width * 9 / 16) / sourceSize.height)
        let shortBand = min(1, (sourceSize.height * 9 / 16) / sourceSize.width)
        // On the portrait screen the sensor's long side runs top to bottom.
        longSideGuide.frame = shownImage.insetBy(dx: shownImage.width * (1 - longBand) / 2, dy: 0)
        shortSideGuide.frame = shownImage.insetBy(dx: 0, dy: shownImage.height * (1 - shortBand) / 2)

        let phoneIsVertical = Int(angle.rounded()) % 180 != 0
        let textRotation = (90 - angle) * .pi / 180
        longSideGuide.configure(title: phoneIsVertical ? "INSTAGRAM" : "YOUTUBE",
                                color: phoneIsVertical ? Self.instagramColor : Self.youtubeColor,
                                labelAtTop: true, textRotation: textRotation)
        shortSideGuide.configure(title: phoneIsVertical ? "YOUTUBE" : "INSTAGRAM",
                                 color: phoneIsVertical ? Self.youtubeColor : Self.instagramColor,
                                 labelAtTop: false, textRotation: textRotation)
    }
}

/// A colored frame with a small label, placed where the two frames don't overlap.
private final class GuideView: UIView {
    private let label = UILabel()
    private var labelAtTop = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.borderWidth = 2
        label.font = .systemFont(ofSize: 13, weight: .heavy)
        label.textColor = .white
        label.textAlignment = .center
        label.layer.cornerRadius = 4
        label.layer.masksToBounds = true
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(title: String, color: UIColor, labelAtTop: Bool, textRotation: CGFloat) {
        self.labelAtTop = labelAtTop
        layer.borderColor = color.cgColor
        label.backgroundColor = color.withAlphaComponent(0.85)
        label.text = "  \(title)  "
        label.transform = .identity
        label.sizeToFit()
        label.transform = CGAffineTransform(rotationAngle: textRotation)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 40
        label.center = labelAtTop
            ? CGPoint(x: bounds.midX, y: inset)
            : CGPoint(x: inset, y: bounds.midY)
    }
}
