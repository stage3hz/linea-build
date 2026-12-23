// Keep Swift in charge of ownership. Both pointers expire at the end of the call.
#if SPEKTR_PHOTOS
enum SpektrPhotos {
    static func upscale(_ image: PixelImage, scale: Int) -> PixelImage? {
        let w = image.width
        let h = image.height
        guard scale == 2 || scale == 4, w > 0, h > 0,
              w <= 8_000_000 / (scale * scale) / h, image.pixels.count == w * h
        else { return nil }

        let count = w * h * scale * scale
        var output = [UInt32](repeating: 0, count: count)
        var written: Int64 = -1
        let status = image.pixels.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                spektr_upscale(source.baseAddress, Int64(source.count),
                               destination.baseAddress, Int64(destination.count),
                               Int64(w), Int64(h), Int64(scale), &written)
            }
        }
        guard status == 0 && written == Int64(count) else { return nil }
        return PixelImage(width: w * scale, height: h * scale, pixels: output)
    }
}
#endif
