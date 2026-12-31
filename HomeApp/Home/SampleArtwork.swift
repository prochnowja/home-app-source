#if DEBUG
import UIKit

/// The sample home's made-up pictures (21b), drawn here so no real artwork is in the repo.
enum SampleArtwork {
    static func image(for key: String) -> UIImage? {
        switch key {
        case "sample-show": show
        case "sample-song": song
        default: nil
        }
    }

    private static let show = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image { context in
        fill(context, .init(red: 0.94, green: 0.65, blue: 0.42, alpha: 1), CGRect(x: 0, y: 0, width: 640, height: 360))
        circle(context, .init(red: 0.99, green: 0.89, blue: 0.71, alpha: 1), center: CGPoint(x: 440, y: 168), radius: 68)
        hills(.init(red: 0.48, green: 0.29, blue: 0.41, alpha: 1), [(0, 260), (160, 140), (280, 240), (380, 168), (640, 320)])
        hills(.init(red: 0.29, green: 0.18, blue: 0.32, alpha: 1), [(0, 300), (220, 240), (400, 300), (640, 260)])
    }

    private static let song = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).image { context in
        fill(context, .init(red: 0.18, green: 0.42, blue: 0.40, alpha: 1), CGRect(x: 0, y: 0, width: 400, height: 400))
        let center = CGPoint(x: 200, y: 200)
        circle(context, .init(red: 0.95, green: 0.78, blue: 0.47, alpha: 1), center: center, radius: 132)
        circle(context, .init(red: 0.85, green: 0.41, blue: 0.31, alpha: 1), center: center, radius: 84)
        circle(context, .init(red: 0.18, green: 0.42, blue: 0.40, alpha: 1), center: center, radius: 32)
    }

    private static func fill(_ context: UIGraphicsImageRendererContext, _ color: UIColor, _ rect: CGRect) {
        color.setFill()
        context.fill(rect)
    }

    private static func circle(_ context: UIGraphicsImageRendererContext, _ color: UIColor, center: CGPoint, radius: CGFloat) {
        color.setFill()
        context.cgContext.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func hills(_ color: UIColor, _ points: [(Int, Int)]) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: 360))
        for (x, y) in points { path.addLine(to: CGPoint(x: x, y: y)) }
        path.addLine(to: CGPoint(x: 640, y: 360))
        path.close()
        color.setFill()
        path.fill()
    }
}
#endif
