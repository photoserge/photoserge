import AVFoundation
import UIKit

/// Subtitle and hook looks. Each one is a complete template: captions and hook title match.
enum CaptionStyle: String, CaseIterable, Identifiable {
    /// White, heavy, black outline.
    case bold
    /// Like bold, and the word being said turns yellow.
    case pop
    /// Black text on a white box.
    case box
    /// White, normal case, soft shadow.
    case clean

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bold: "Bold"
        case .pop: "Pop"
        case .box: "Box"
        case .clean: "Clean"
        }
    }

    static var saved: CaptionStyle {
        get { CaptionStyle(rawValue: UserDefaults.standard.string(forKey: "captionStyle") ?? "") ?? .pop }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "captionStyle") }
    }

    fileprivate static let yellow = UIColor(red: 1, green: 0.87, blue: 0.2, alpha: 1)

    var uppercase: Bool { self != .clean }
    var highlightsSpokenWord: Bool { self == .pop }
    var hasOutline: Bool { self == .bold || self == .pop }

    func textColor(hook: Bool) -> UIColor {
        switch self {
        case .pop: hook ? Self.yellow : .white
        case .box: .black
        case .bold, .clean: .white
        }
    }

    func boxColor(hook: Bool) -> UIColor? {
        switch self {
        case .box: .white
        case .clean: hook ? UIColor.black.withAlphaComponent(0.6) : nil
        case .bold, .pop: nil
        }
    }
}

/// Draws subtitle and hook text into images.
enum TextArt {
    static func image(words: [String], highlight: Int? = nil, style: CaptionStyle, hook: Bool,
                      fontSize: CGFloat, maxWidth: CGFloat) -> UIImage {
        let font = UIFont.systemFont(ofSize: fontSize, weight: style == .clean ? .bold : .black)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = 0.92

        var attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        if style == .clean {
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.7)
            shadow.shadowBlurRadius = fontSize * 0.15
            shadow.shadowOffset = CGSize(width: 0, height: fontSize * 0.04)
            attributes[.shadow] = shadow
        }

        let text = NSMutableAttributedString()
        for (index, word) in words.enumerated() {
            var wordAttributes = attributes
            wordAttributes[.foregroundColor] = index == highlight ? CaptionStyle.yellow : style.textColor(hook: hook)
            let shown = style.uppercase ? word.uppercased() : word
            text.append(NSAttributedString(string: index < words.count - 1 ? shown + " " : shown, attributes: wordAttributes))
        }

        let box = style.boxColor(hook: hook)
        let padding = box != nil ? fontSize * 0.35 : fontSize * 0.15
        let textBounds = text.boundingRect(
            with: CGSize(width: max(maxWidth - padding * 2, fontSize), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).integral
        let size = CGSize(width: textBounds.width + padding * 2, height: textBounds.height + padding * 2)
        let textRect = CGRect(x: padding, y: padding, width: textBounds.width, height: textBounds.height)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            if let box {
                box.setFill()
                UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: fontSize * 0.25).fill()
            }
            if style.hasOutline {
                // A thick stroke drawn first, then the fill on top, gives a clean outline.
                let outline = NSMutableAttributedString(attributedString: text)
                outline.addAttributes([.strokeColor: UIColor.black, .strokeWidth: 18],
                                      range: NSRange(location: 0, length: outline.length))
                outline.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
            text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }
}

/// A few words shown together on screen, with times in the edited video.
struct CaptionChunk {
    let words: [String]
    let wordStarts: [Double]
    let start: Double
    let end: Double
}

enum Overlay {
    static let hookDuration = 3.0

    /// Groups words into short on-screen lines, in edited-video time.
    static func chunks(words: [Word], keep: [ClosedRange<Double>], vertical: Bool) -> [CaptionChunk] {
        let maxWords = vertical ? 3 : 6
        let maxCharacters = vertical ? 18 : 36

        struct Timed { let text: String; let start: Double; let end: Double }
        let timed: [Timed] = words.compactMap { word in
            guard !Cutter.fillers.contains(word.plain),
                  let start = Cutter.editedTime(word.start, in: keep) ?? Cutter.editedTime(word.end, in: keep) else { return nil }
            let end = Cutter.editedTime(word.end, in: keep) ?? start + (word.end - word.start)
            return Timed(text: word.text, start: start, end: max(end, start + 0.05))
        }

        var groups: [[Timed]] = []
        var current: [Timed] = []
        for word in timed {
            if let last = current.last {
                let characters = current.map(\.text.count).reduce(0, +) + current.count + word.text.count
                let sentenceEnded = last.text.last.map { ".?!".contains($0) } ?? false
                if current.count >= maxWords || characters > maxCharacters || sentenceEnded || word.start - last.end > 0.6 {
                    groups.append(current)
                    current = []
                }
            }
            current.append(word)
        }
        if !current.isEmpty { groups.append(current) }

        return groups.enumerated().map { index, group in
            let nextStart = index + 1 < groups.count ? groups[index + 1][0].start : .infinity
            return CaptionChunk(words: group.map(\.text),
                                wordStarts: group.map(\.start),
                                start: group[0].start,
                                end: min(nextStart, group[group.count - 1].end + 0.4))
        }
    }

    /// The layer with all timed subtitles and the hook, sized to the video.
    static func layer(chunks: [CaptionChunk], hook: String?, style: CaptionStyle, renderSize: CGSize) -> CALayer {
        let vertical = renderSize.height > renderSize.width
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: renderSize)

        // Text is drawn at 720p sharpness and scaled up, which keeps memory low on long takes.
        let rasterScale = min(1, 720 / min(renderSize.width, renderSize.height))
        // One image per word (Pop style) only while that stays small in memory.
        let highlightWords = style.highlightsSpokenWord && chunks.map(\.words.count).reduce(0, +) <= 600

        func add(_ image: UIImage, centerFromTop: CGPoint, start: Double, end: Double, pop: Bool) {
            let layer = CALayer()
            layer.bounds = CGRect(x: 0, y: 0, width: image.size.width / rasterScale, height: image.size.height / rasterScale)
            // Core Animation in video export puts the origin at the bottom left.
            layer.position = CGPoint(x: centerFromTop.x, y: renderSize.height - centerFromTop.y)
            layer.contents = image.cgImage
            layer.contentsGravity = .resize
            layer.opacity = 0

            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 1
            show.toValue = 1
            show.beginTime = AVCoreAnimationBeginTimeAtZero + start
            show.duration = max(end - start, 0.05)
            show.isRemovedOnCompletion = false
            layer.add(show, forKey: "show")

            if pop {
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.6
                grow.toValue = 1
                grow.beginTime = AVCoreAnimationBeginTimeAtZero + start
                grow.duration = 0.2
                grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                grow.isRemovedOnCompletion = false
                layer.add(grow, forKey: "pop")
            }
            root.addSublayer(layer)
        }

        let width = renderSize.width
        let height = renderSize.height

        let captionSize = (vertical ? width * 0.075 : height * 0.07) * rasterScale
        let captionWidth = (vertical ? width * 0.86 : width * 0.7) * rasterScale
        let captionCenter = CGPoint(x: width / 2, y: height * (vertical ? 0.7 : 0.86))
        for chunk in chunks {
            if highlightWords {
                for index in chunk.words.indices {
                    let start = chunk.wordStarts[index]
                    let end = index + 1 < chunk.words.count ? chunk.wordStarts[index + 1] : chunk.end
                    let image = TextArt.image(words: chunk.words, highlight: index, style: style, hook: false,
                                              fontSize: captionSize, maxWidth: captionWidth)
                    add(image, centerFromTop: captionCenter, start: start, end: end, pop: index == 0)
                }
            } else {
                let image = TextArt.image(words: chunk.words, style: style, hook: false,
                                          fontSize: captionSize, maxWidth: captionWidth)
                add(image, centerFromTop: captionCenter, start: chunk.start, end: chunk.end, pop: true)
            }
        }

        if let hook, !hook.trimmingCharacters(in: .whitespaces).isEmpty {
            let hookWords = hook.split(separator: " ").map(String.init)
            let image = TextArt.image(words: hookWords, style: style, hook: true,
                                      fontSize: (vertical ? width * 0.11 : height * 0.12) * rasterScale,
                                      maxWidth: (vertical ? width * 0.88 : width * 0.75) * rasterScale)
            add(image, centerFromTop: CGPoint(x: width / 2, y: height * (vertical ? 0.24 : 0.3)),
                start: 0, end: hookDuration, pop: true)
        }
        return root
    }
}
