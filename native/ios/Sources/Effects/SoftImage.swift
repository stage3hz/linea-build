import Accelerate
import CoreImage
import UIKit

/// The screen shows its foreground immediately. A serial worker limits temporary image memory
/// and reuses a lazy Core Image context for non-bitmap inputs.
enum SoftImage {
    private static let queue = DispatchQueue(label: "invizent.soft-image", qos: .userInitiated)
    private static let context = CIContext(options: [.cacheIntermediates: false])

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
        if base.imageOrientation == .up, let source = base.cgImage,
           let result = bitmapBlur(source, radius: radius) {
            return UIImage(cgImage: result)
        }
        guard let original = CIImage(image: base), let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        let longest = max(original.extent.width, original.extent.height)
        guard longest.isFinite, longest > 0 else { return nil }
        let scale = min(1, 1024 / longest)
        let input = scale == 1 ? original : original.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius * scale, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        guard let made = context.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: made)
    }

    /// Three box filters approximate a Gaussian without compiling a Core Image kernel on a cold launch.
    /// Each pass has variance (width² − 1)/12, so an odd width close to 2 × radius gives the target spread.
    /// Only derived soft layers are resampled. The original foreground stays untouched.
    private static func bitmapBlur(_ source: CGImage, radius: CGFloat) -> CGImage? {
        let longest = max(source.width, source.height)
        guard longest > 0, radius.isFinite, radius > 0 else { return nil }
        let scale = min(1, 1024 / CGFloat(longest))
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(source.height) * scale).rounded()))
        let space = CGColorSpaceCreateDeviceRGB()
        func surface() -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        }
        guard let first = surface(), let second = surface() else { return nil }
        first.interpolationQuality = .high
        first.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Keep both owning contexts alive while vImage accesses the storage they allocated.
        return withExtendedLifetime((first, second)) { () -> CGImage? in
            guard let a = first.data, let b = second.data else { return nil }
            var input = vImage_Buffer(data: a, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: first.bytesPerRow)
            var output = vImage_Buffer(data: b, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: second.bytesPerRow)
            let half = min(CGFloat(max(width, height)), max(1, floor(radius * scale)))
            let kernel = UInt32(half) * 2 + 1
            for _ in 0..<3 {
                let status = vImageBoxConvolve_ARGB8888(&input, &output, nil, 0, 0, kernel, kernel,
                                                        nil, vImage_Flags(kvImageEdgeExtend))
                guard status == kvImageNoError else { return nil }
                swap(&input, &output)
            }
            return second.makeImage()
        }
    }
}
