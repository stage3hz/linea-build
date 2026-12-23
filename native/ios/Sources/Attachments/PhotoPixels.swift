import CoreGraphics
import CoreImage
import Foundation
import Vision

// Attachments: the photo editor's pixel effects, ported verbatim from the reference's native module
// (mobile/modules/linea-photo/ios/PhotoPixels.swift, PhotoBackground.swift and PhotoFiles.swift `pixels`/`image`).
// Everything runs on this device: «Убрать объект» fills the painted area from its neighbours (no model),
// «Фон» uses the system's Vision foreground mask (iOS 17), «Улучшить» is the reference's document filter and
// bicubic enlargement. No photo leaves the phone for any of it.

struct PhotoFailure: Error { let reason: String; init(_ reason: String) { self.reason = reason } }
struct PixelImage { let width: Int; let height: Int; let pixels: [UInt32] }
struct PhotoPoint { let x: Double; let y: Double }
struct PhotoStroke { let radius: Double; let points: [PhotoPoint] }
/// Pen line: RGB colour (0xRRGGBB), full width as a share of min(width,height).
struct PhotoDrawing { let color: UInt32; let width: Double; let points: [PhotoPoint] }

enum PhotoPixels {
  private static func channel(_ p: UInt32, _ shift: UInt32) -> Int { Int((p >> shift) & 255) }
  private static func color(_ a: Int, _ r: Int, _ g: Int, _ b: Int) -> UInt32 {
    UInt32(a) << 24 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
  }
  private static func byte(_ value: Double) -> Int { max(0,min(255,Int(value.rounded()))) }
  static func whiteBackground(_ image: PixelImage) -> PixelImage {
    let output = image.pixels.map { pixel -> UInt32 in
      let a = channel(pixel,24)
      func blend(_ shift: UInt32) -> Int { (channel(pixel,shift)*a+255*(255-a)+127)/255 }
      return color(255,blend(16),blend(8),blend(0))
    }
    return PixelImage(width:image.width,height:image.height,pixels:output)
  }
  /// Normalised brightness at or below which a pixel is pure ink, and at or above which it is paper.
  static let bwInk: Float = 120
  static let bwPaper: Float = 200
  // Only the colour branch reads the opaque pixel array. The monochrome branch
  // can compute luminance directly from straight ARGB without a white RGB image.
  private static func documentInput(_ image: PixelImage, monochrome: Bool) -> (PixelImage, [UInt8]) {
    #if SPEKTR_DOCUMENT
    if monochrome, let values = SpektrScan.luminance(image) {
      return (image, values)
    }
    #endif
    let opaque = whiteBackground(image)
    // Split into typed steps: one long expression made the Swift type checker time out on slower Macs.
    let luma = opaque.pixels.map { pixel -> UInt8 in
      let r: Int = channel(pixel,16)*77
      let g: Int = channel(pixel,8)*150
      let b: Int = channel(pixel,0)*29
      return UInt8((r+g+b+128)/256)
    }
    return (opaque, luma)
  }
  static func document(_ image: PixelImage, monochrome: Bool) -> PixelImage {
    let (opaque, luma) = documentInput(image, monochrome: monochrome)
    let side = min(image.width,image.height)
    if monochrome {
      // Scanner-style black and white. Paper brightness is a local maximum only a little wider
      // than a pen stroke (side/130), smoothed by the same radius: it follows shadows, creases and
      // stains closely, so dividing by it leaves only the ink. A soft ramp keeps letters anti-aliased.
      let paperRadius = max(2,side/130)
      let paper = boxBlur(maxFilter(luma,width:image.width,height:image.height,radius:paperRadius),width:image.width,height:image.height,radius:paperRadius)
      let output = luma.indices.map { i -> UInt32 in
        let value = min(Float(255),Float(luma[i])*255/max(24,paper[i]))
        let level = byte(Double(max(0,min(1,(value-bwInk)/(bwPaper-bwInk))))*255)
        return color(255,level,level,level)
      }
      return PixelImage(width:image.width,height:image.height,pixels:output)
    }
    // Paper brightness: local maximum, then a blur no wider than that maximum,
    // so the estimate never spills from bright paper into shadows or the table.
    let closeRadius = max(2,side/40)
    let localMax = maxFilter(luma,width:image.width,height:image.height,radius:closeRadius)
    let illumination = boxBlur(localMax,width:image.width,height:image.height,radius:max(2,closeRadius/2))
    let output = opaque.pixels.enumerated().map { index, pixel -> UInt32 in
      let divisor = max(16,Double(illumination[index]))
      return color(255,byte(Double(channel(pixel,16))*255/divisor),byte(Double(channel(pixel,8))*255/divisor),byte(Double(channel(pixel,0))*255/divisor))
    }
    return PixelImage(width:image.width,height:image.height,pixels:output)
  }
  private static func maxFilter(_ input: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
    var horizontal = [UInt8](repeating:0,count:input.count)
    var output = horizontal
    for y in 0..<height { maxLine(length:width,radius:radius,read:{Int(input[y*width+$0])},write:{horizontal[y*width+$0]=UInt8($1)}) }
    for x in 0..<width { maxLine(length:height,radius:radius,read:{Int(horizontal[$0*width+x])},write:{output[$0*width+x]=UInt8($1)}) }
    return output
  }
  private static func maxLine(length: Int, radius: Int, read: (Int)->Int, write: (Int,Int)->Void) {
    var queue = [Int](repeating:0,count:length)
    var head = 0; var tail = 0; var added = -1
    for position in 0..<length {
      let end = min(length-1,position+radius)
      while added < end {
        added += 1
        while tail > head && read(queue[tail-1]) <= read(added) { tail -= 1 }
        queue[tail] = added; tail += 1
      }
      while tail > head && queue[head] < position-radius { head += 1 }
      write(position,read(queue[head]))
    }
  }
  private static func blurFloat(_ input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
    var horizontal = [Float](repeating:0,count:input.count)
    var output = horizontal
    for y in 0..<height { blurLine(length:width,radius:radius,read:{input[y*width+$0]},write:{horizontal[y*width+$0]=$1}) }
    for x in 0..<width { blurLine(length:height,radius:radius,read:{horizontal[$0*width+x]},write:{output[$0*width+x]=$1}) }
    return output
  }
  private static func boxBlur(_ input: [UInt8], width: Int, height: Int, radius: Int) -> [Float] {
    var horizontal = [Float](repeating:0,count:input.count)
    var output = horizontal
    for y in 0..<height { blurLine(length:width,radius:radius,read:{Float(input[y*width+$0])},write:{horizontal[y*width+$0]=$1}) }
    for x in 0..<width { blurLine(length:height,radius:radius,read:{horizontal[$0*width+x]},write:{output[$0*width+x]=$1}) }
    return output
  }
  private static func blurLine(length: Int, radius: Int, read: (Int)->Float, write: (Int,Float)->Void) {
    var sum = 0.0; var start = 0; var end = -1
    for position in 0..<length {
      let desiredEnd = min(length-1,position+radius)
      while end < desiredEnd { end += 1; sum += Double(read(end)) }
      let desiredStart = max(0,position-radius)
      while start < desiredStart { sum -= Double(read(start)); start += 1 }
      write(position,Float(sum/Double(end-start+1)))
    }
  }
  static func inpaint(_ image: PixelImage, strokes: [PhotoStroke]) throws -> PixelImage {
    if strokes.isEmpty { return image }
    let mask = try strokeMask(width:image.width,height:image.height,strokes:strokes)
    let count = mask.filter{$0}.count
    if count == 0 { throw PhotoFailure("EMPTY_MASK") }
    if count*5 > mask.count { throw PhotoFailure("MASK_TOO_LARGE") }
    var output = image.pixels; var scratch = image.pixels
    var known = mask.map{!$0}; var queued = [Bool](repeating:false,count:mask.count)
    var queue = [Int](); queue.reserveCapacity(count)
    for i in mask.indices where mask[i] {
      if hasKnownNeighbor(i,width:image.width,height:image.height,known:known) { queue.append(i); queued[i]=true }
    }
    var head = 0
    while head < queue.count {
      let at = queue[head]; head += 1
      output[at] = try neighborColor(at,width:image.width,height:image.height,pixels:output,known:known)
      known[at] = true
      neighbors(at,width:image.width,height:image.height) { next in
        if mask[next] && !queued[next] { queued[next]=true; queue.append(next) }
      }
    }
    if head != count { throw PhotoFailure("EMPTY_BOUNDARY") }
    for _ in 0..<4 {
      for i in queue { scratch[i] = try neighborColor(i,width:image.width,height:image.height,pixels:output,known:nil) }
      swap(&output,&scratch)
    }
    return PixelImage(width:image.width,height:image.height,pixels:output)
  }
  /// Pixels within `radius` (share of min side) plus `extra` pixels of each polyline.
  static func strokeMask(width: Int, height: Int, strokes: [PhotoStroke], extra: Double = 0) throws -> [Bool] {
    var mask = [Bool](repeating:false,count:width*height); var budget = 0
    for stroke in strokes {
      let radius = max(1,stroke.radius*Double(min(width,height)))+extra
      let segments = max(1,stroke.points.count-1)
      for index in 0..<segments {
        let start = stroke.points[index]; let end = stroke.points[min(index+1,stroke.points.count-1)]
        let ax = start.x*Double(width-1); let ay = start.y*Double(height-1)
        let bx = end.x*Double(width-1); let by = end.y*Double(height-1)
        let x0 = max(0,Int(floor(min(ax,bx)-radius))); let x1 = min(width-1,Int(ceil(max(ax,bx)+radius)))
        let y0 = max(0,Int(floor(min(ay,by)-radius))); let y1 = min(height-1,Int(ceil(max(ay,by)+radius)))
        if x0 > x1 || y0 > y1 { continue } // Entirely outside (a stroke beyond the crop edge); x0...x1 would trap.
        budget += (x1-x0+1)*(y1-y0+1)
        if budget > 60_000_000 { throw PhotoFailure("MASK_TOO_COMPLEX") }
        let dx = bx-ax; let dy = by-ay; let squared = dx*dx+dy*dy
        for y in y0...y1 { for x in x0...x1 {
          let distance = squared == 0 ? 0 : ((Double(x)-ax)*dx+(Double(y)-ay)*dy)/squared
          let t = max(0,min(1,distance)); let px = Double(x)-ax-t*dx; let py = Double(y)-ay-t*dy
          if px*px+py*py <= radius*radius { mask[y*width+x]=true }
        }}
      }
    }
    return mask
  }
  private static func neighbors(_ index: Int, width: Int, height: Int, visit: (Int)->Void) {
    let x = index%width; let y = index/width
    for dy in -1...1 { for dx in -1...1 {
      let nx = x+dx; let ny = y+dy
      if (dx != 0 || dy != 0) && nx >= 0 && nx < width && ny >= 0 && ny < height { visit(ny*width+nx) }
    }}
  }
  private static func hasKnownNeighbor(_ at: Int, width: Int, height: Int, known: [Bool]) -> Bool {
    var found = false; neighbors(at,width:width,height:height){if known[$0]{found=true}}; return found
  }
  private static func neighborColor(_ at: Int, width: Int, height: Int, pixels: [UInt32], known: [Bool]?) throws -> UInt32 {
    var a=0; var r=0; var g=0; var b=0; var count=0
    neighbors(at,width:width,height:height) { index in
      if known == nil || known![index] {
        let p=pixels[index]; a += channel(p,24); r += channel(p,16); g += channel(p,8); b += channel(p,0); count += 1
      }
    }
    if count == 0 { throw PhotoFailure("EMPTY_BOUNDARY") }
    return color((a+count/2)/count,(r+count/2)/count,(g+count/2)/count,(b+count/2)/count)
  }
  private static func cubic(_ x: Double) -> Double {
    let t=abs(x)
    if t <= 1 { return (1.5*t-2.5)*t*t+1 }
    if t < 2 { return ((-0.5*t+2.5)*t-4)*t+2 }
    return 0
  }
  static func upscale(_ image: PixelImage, scale:Int=2) throws -> PixelImage {
    // Check before multiplying, allocating or falling back to the original code.
    guard scale == 2 || scale == 4, image.width > 0, image.height > 0 else {
      throw PhotoFailure("INVALID_OPTIONS")
    }
    guard image.width <= 8_000_000 / (scale * scale) / image.height else {
      throw PhotoFailure("OUTPUT_TOO_LARGE")
    }
    guard image.pixels.count == image.width * image.height else {
      throw PhotoFailure("INVALID_OPTIONS")
    }
    #if SPEKTR_PHOTOS
    if let fast = SpektrPhotos.upscale(image, scale: scale) { return fast }
    #if SPEKTR_REQUIRE_NATIVE
    // Timing harness only. A fallback would invalidate the comparison.
    if scale > 1 { throw PhotoFailure("NATIVE_TEST_FAILED") }
    #endif
    #endif
    return try upscaleSwift(image, scale: scale)
  }
  static func upscaleSwift(_ image: PixelImage, scale:Int=2) throws -> PixelImage {
    if scale != 2 && scale != 4 { throw PhotoFailure("INVALID_OPTIONS") }
    let width=image.width*scale; let height=image.height*scale
    if width*height > 8_000_000 { throw PhotoFailure("OUTPUT_TOO_LARGE") }
    var output=[UInt32](repeating:0,count:width*height)
    for y in 0..<height { for x in 0..<width {
      output[y*width+x]=bicubicPixel(image,x:(Double(x)+0.5)/Double(scale)-0.5,y:(Double(y)+0.5)/Double(scale)-0.5)
    }}
    return PixelImage(width:width,height:height,pixels:output)
  }
  private static func bicubicPixel(_ image: PixelImage, x: Double, y: Double) -> UInt32 {
    let ix=Int(floor(x)); let iy=Int(floor(y)); var alpha=0.0; var r=0.0; var g=0.0; var b=0.0
    for dy in -1...2 { for dx in -1...2 {
      let weight=cubic(x-Double(ix+dx))*cubic(y-Double(iy+dy))
      let pixel=image.pixels[max(0,min(image.height-1,iy+dy))*image.width+max(0,min(image.width-1,ix+dx))]
      let a=Double(channel(pixel,24)); alpha += a*weight
      r += Double(channel(pixel,16))*a*weight; g += Double(channel(pixel,8))*a*weight; b += Double(channel(pixel,0))*a*weight
    }}
    if alpha <= 0.5 { return 0 }
    return color(byte(alpha),byte(r/alpha),byte(g/alpha),byte(b/alpha))
  }
}

enum PhotoBackground {
  static func capabilities() -> [String:Any] {
    var result:[String:Any]=["backgroundRemoval":false,"backgroundReady":false,"objectRemoval":"diffusion","upscale":"bicubic","maxPlainPixels":16_000_000,"maxProcessingPixels":4_000_000,"maxOutputPixels":8_000_000]
    if #available(iOS 18.0, *) {
      result["hdrPreservation"]=true
      result["hdrReason"]="HDR-фото с картой яркости ISO сохраняются при обрезке, повороте, рисовании и удалении объектов."
    } else {
      result["hdrPreservation"]=false
      result["hdrReason"]="HDR сохраняется при правках на iOS 18 и новее. Здесь HDR-фото можно отправить с обычной яркостью."
    }
    if #available(iOS 17.0, *) {
      result["backgroundRemoval"]=true;result["backgroundReady"]=true
    }else { result["backgroundReason"]="Удаление фона на iPhone требует iOS 17 или новее." }
    return result
  }
  static func foreground(_ image: CGImage) throws -> CGImage {
    guard #available(iOS 17.0, *) else { throw PhotoFailure("BACKGROUND_UNAVAILABLE") }
    let request=VNGenerateForegroundInstanceMaskRequest()
    let handler=VNImageRequestHandler(cgImage:image,orientation:.up,options:[:])
    try handler.perform([request])
    guard let result=request.results?.first,!result.allInstances.isEmpty else { throw PhotoFailure("NO_FOREGROUND") }
    let buffer=try result.generateMaskedImage(ofInstances:result.allInstances,from:handler,croppedToInstancesExtent:false)
    let input=CIImage(cvPixelBuffer:buffer)
    guard let space=CGColorSpace(name:CGColorSpace.sRGB) else { throw PhotoFailure("PROCESSING_FAILED") }
    let context=CIContext(options:[.workingColorSpace:space,.outputColorSpace:space])
    defer{context.clearCaches()}
    guard let foreground=context.createCGImage(input,from:CGRect(x:0,y:0,width:image.width,height:image.height),format:.RGBA8,colorSpace:space,deferred:false),
      foreground.width==image.width,foreground.height==image.height else { throw PhotoFailure("NO_FOREGROUND") }
    return foreground
  }
}

/// The reference's PhotoFiles `pixels`/`image`: straight (not premultiplied) ARGB words to and from an sRGB bitmap.
enum PhotoBitmap {
  static func pixels(_ image: CGImage) throws -> PixelImage {
    var bytes=[UInt8](repeating:0,count:image.width*image.height*4)
    let success=bytes.withUnsafeMutableBytes { raw -> Bool in
      guard let space=CGColorSpace(name:CGColorSpace.sRGB),let context=CGContext(data:raw.baseAddress,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
      context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height));return true
    }
    if !success { throw PhotoFailure("OUT_OF_MEMORY") }
    var pixels=[UInt32](repeating:0,count:image.width*image.height)
    for i in pixels.indices {
      let a=Int(bytes[i*4+3])
      if a>0 {
        let r=min(255,(Int(bytes[i*4])*255+a/2)/a)
        let g=min(255,(Int(bytes[i*4+1])*255+a/2)/a)
        let b=min(255,(Int(bytes[i*4+2])*255+a/2)/a)
        pixels[i]=UInt32(a)<<24 | UInt32(r)<<16 | UInt32(g)<<8 | UInt32(b)
      }
    }
    return PixelImage(width:image.width,height:image.height,pixels:pixels)
  }
  static func image(_ value: PixelImage) throws -> CGImage {
    var bytes=[UInt8](repeating:0,count:value.pixels.count*4)
    for i in value.pixels.indices {
      let p=value.pixels[i];let a=Int(p>>24)
      bytes[i*4]=UInt8((Int((p>>16)&255)*a+127)/255)
      bytes[i*4+1]=UInt8((Int((p>>8)&255)*a+127)/255)
      bytes[i*4+2]=UInt8((Int(p&255)*a+127)/255)
      bytes[i*4+3]=UInt8(a)
    }
    guard let space=CGColorSpace(name:CGColorSpace.sRGB),let provider=CGDataProvider(data:Data(bytes) as CFData),
      let image=CGImage(width:value.width,height:value.height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:value.width*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { throw PhotoFailure("PROCESSING_FAILED") }
    return image
  }

  /// The reference's `protect` wording for a failure of the editor (LinePhotoModule.swift).
  static func words(_ error: Error) -> String {
    switch (error as? PhotoFailure)?.reason ?? "PROCESSING_FAILED" {
    case "DOWNSAMPLE_REQUIRED": return "Для этого режима нужно уменьшить фото. Подтвердите уменьшение в редакторе."
    case "BACKGROUND_UNAVAILABLE": return "Удаление фона на iPhone требует iOS 17 или новее."
    case "NO_FOREGROUND": return "Не удалось выделить объект. Попробуйте другое фото."
    case "MASK_TOO_LARGE": return "Отметьте меньшую область: удаление доступно максимум для 20% изображения."
    case "MASK_TOO_COMPLEX": return "Слишком сложная маска. Сотрите часть штрихов и повторите."
    case "IMAGE_TOO_LARGE": return "Фото превышает ограничение размера редактора."
    case "OUTPUT_TOO_LARGE": return "Фото превышает 20 МБ. Разрешите уменьшение фото в редакторе и повторите."
    case "OUT_OF_MEMORY": return "Для обработки фото не хватает памяти. Выберите меньшее изображение."
    case "INCOMPATIBLE_OPTIONS": return "Прозрачный фон требует PNG. Режим документа и замена фона применяются отдельно."
    default: return "Не удалось обработать фото. Исходное изображение не отправлено."
    }
  }
}
