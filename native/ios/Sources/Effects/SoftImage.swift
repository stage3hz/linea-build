import CoreImage
import UIKit

/// The screen shows its foreground immediately. A serial worker limits temporary image memory
/// and reuses its lazy Core Image contexts.
enum SoftImage {
    private static let queue = DispatchQueue(label: "invizent.soft-image", qos: .userInitiated)
    private static let context = CIContext(options: [.cacheIntermediates: false])

    // Tiny images such as the player's 160-pixel background can skip GPU pipeline setup.
    private static let smallContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])

    /// Radius and the optional square crop size are in pixels. Only the blurred layer is reduced.
    /// Cancelling skips queued jobs. The owner also checks the current image when a running job returns.
    @discardableResult
    static func blur(_ image: UIImage, radius: CGFloat, squareSide: CGFloat? = nil, tint: UIColor? = nil,
                     completion: @escaping (UIImage?) -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem {
            let result = autoreleasepool {
                render(image.images?.first ?? image, radius: radius, squareSide: squareSide, tint: tint)
            }
            DispatchQueue.main.async { completion(result) }
        }
        queue.async(execute: work)
        return work
    }

    private static func render(_ picture: UIImage, radius: CGFloat, squareSide: CGFloat?, tint: UIColor?) -> UIImage? {
        let base: UIImage
        if let side = squareSide {
            let box = CGRect(x: 0, y: 0, width: side, height: side)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            base = UIGraphicsImageRenderer(size: box.size, format: format).image { renderer in
                picture.draw(in: box)
                if let tint {
                    tint.setFill()
                    renderer.fill(box, blendMode: .sourceIn)
                }
            }
        } else {
            base = picture
        }
        guard let original = CIImage(image: base), let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        let longest = max(original.extent.width, original.extent.height)
        guard longest.isFinite, longest > 0 else { return nil }
        let scale = min(1, 1024 / longest)
        let input = scale == 1 ? original : original.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius * scale, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        if longest <= 160, let made = smallContext.createCGImage(output, from: input.extent) {
            return UIImage(cgImage: made)
        }
        guard let made = context.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: made)
    }
}
