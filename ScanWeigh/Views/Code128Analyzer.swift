import Foundation
import CoreGraphics
import CoreVideo
import ZXingCpp

/// iOS 版 Code128 扫码分析器，移植自安卓 Dt50Code128Analyzer + zxing_jni.cpp：
/// 1) 正常帧只扫中心横向识别带 + 2%~98% 对比度拉伸 + zxing-cpp（仅 Code128，轻量主路径）
/// 2) 连续失败 2 帧后才启用兜底：高灵敏度开启时补扫上/下带（覆盖全屏），
///    并在中心带轮流尝试原始灰度、局部对比度、固定阈值、横向锐化、±15°/±30° 旋转
/// 3) 每帧只额外尝试一种兜底策略，成功即停并重置失败状态
final class Code128Analyzer {

    private enum Strategy: Int {
        case primary = 0
        case raw = 1
        case fixedThreshold = 2
        case localContrast = 3
        case sharpen = 4
        case rotateUp15 = 5
        case rotateDown15 = 6
        case rotateUp30 = 7
        case rotateDown30 = 8
        case primaryFull = 9
    }

    private static let centerFallbackStrategies: [Strategy] = [
        .primaryFull,
        .raw,
        .localContrast,
        .fixedThreshold,
        .sharpen,
        .rotateUp15,
        .rotateDown15,
        .rotateUp30,
        .rotateDown30
    ]

    private let bandHeight: Int
    var fullFallbackEnabled: Bool

    private var histogram = [Int](repeating: 0, count: 256)
    private var lut = [UInt8](repeating: 0, count: 256)
    private var frame = [UInt8]()
    private var enhanced = [UInt8]()
    private var rawBand = [UInt8]()
    private var temp = [UInt8]()
    private var prefix = [Int]()

    private var failStreak = 0
    private var attemptIndex = 0

    private let primaryReader: ZXIBarcodeReader
    private let fullReader: ZXIBarcodeReader
    private let fixedReader: ZXIBarcodeReader
    private let grayColorSpace = CGColorSpaceCreateDeviceGray()

    init(bandHeight: Int = 720, fullFallbackEnabled: Bool = true) {
        self.bandHeight = bandHeight
        self.fullFallbackEnabled = fullFallbackEnabled

        primaryReader = ZXIBarcodeReader()
        primaryReader.options = Self.makeOptions(binarizer: .localAverage, full: false)

        fullReader = ZXIBarcodeReader()
        fullReader.options = Self.makeOptions(binarizer: .localAverage, full: true)

        fixedReader = ZXIBarcodeReader()
        fixedReader.options = Self.makeOptions(binarizer: .fixedThreshold, full: true)
    }

    private static func makeOptions(binarizer: ZXIBinarizer, full: Bool) -> ZXIReaderOptions {
        let options = ZXIReaderOptions()
        // CODE_128 在 ZXIFormat 中 rawValue = 5（直接写数值，避开枚举导入命名差异）
        options.formats = [NSNumber(value: 5)]
        options.tryHarder = true
        options.tryRotate = full
        options.tryInvert = full
        options.tryDownscale = true
        options.minLineCount = 1
        options.binarizer = binarizer
        options.textMode = .plain
        return options
    }

    /// 恢复扫描/暂停时重置失败计数与兜底轮换
    func reset() {
        failStreak = 0
        attemptIndex = 0
    }

    /// 分析一帧相机 Y 平面像素（420f / 420v 的 plane 0 即亮度）
    func analyze(pixelBuffer: CVPixelBuffer) -> String? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        guard width > 0, height > 0,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
            return nil
        }
        let src = base.assumingMemoryBound(to: UInt8.self)
        let total = width * height
        if frame.count != total {
            frame = [UInt8](repeating: 0, count: total)
        }
        frame.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            for y in 0..<height {
                dstBase.advanced(by: y * width).update(from: src.advanced(by: y * bytesPerRow), count: width)
            }
        }
        return analyzeGrayFrame(width: width, height: height)
    }

    private func analyzeGrayFrame(width: Int, height: Int) -> String? {
        let band = min(bandHeight, height)
        guard band > 0, width > 0 else { return nil }
        let size = width * band
        if enhanced.count != size {
            enhanced = [UInt8](repeating: 0, count: size)
        }
        let centerTop = (height - band) / 2

        // 主路径：中心带 + 2%~98% 对比度拉伸 + zxing-cpp LocalAverage（轻量，不旋转/不反白）
        stretchBand(width: width, top: centerTop, band: band)
        if let text = decodeGray(enhanced, width: width, height: band, reader: primaryReader), !text.isEmpty {
            return finishSuccess(text)
        }

        failStreak += 1

        // 连续失败 2 帧后才启用兜底，避免偶发模糊/运动帧拖慢正常扫码
        if failStreak >= 2 {
            if let text = runFailureFallback(width: width, height: height, band: band, centerTop: centerTop), !text.isEmpty {
                return finishSuccess(text)
            }
        }
        return nil
    }

    private func finishSuccess(_ text: String) -> String {
        failStreak = 0
        attemptIndex = 0
        return text
    }

    private func runFailureFallback(width: Int, height: Int, band: Int, centerTop: Int) -> String? {
        let canScanExtraBands = fullFallbackEnabled && height > band
        let centerStrategies = Self.centerFallbackStrategies
        let extraCount = (canScanExtraBands ? 2 : 0) + centerStrategies.count
        let idx = attemptIndex % extraCount
        attemptIndex += 1

        if canScanExtraBands && idx < 2 {
            // 上带 / 下带：各自按自身亮度重新拉伸后再解码，覆盖偏上/偏下的条码
            let roiTop = idx == 0 ? 0 : height - band
            stretchBand(width: width, top: roiTop, band: band)
            return decodeGray(enhanced, width: width, height: band, reader: fullReader)
        }

        let strategy = centerStrategies[(canScanExtraBands ? idx - 2 : idx) % centerStrategies.count]
        let size = width * band
        switch strategy {
        case .primaryFull:
            return decodeGray(enhanced, width: width, height: band, reader: fullReader)
        case .raw:
            loadRawBand(width: width, top: centerTop, band: band)
            return decodeGray(rawBand, width: width, height: band, reader: fullReader)
        case .localContrast:
            loadRawBand(width: width, top: centerTop, band: band)
            buildLocalContrast(width: width, height: band)
            return decodeGray(temp, width: width, height: band, reader: fullReader)
        case .fixedThreshold:
            return decodeGray(enhanced, width: width, height: band, reader: fixedReader)
        case .sharpen:
            buildHorizontalSharpen(width: width, height: band)
            return decodeGray(temp, width: width, height: band, reader: fullReader)
        case .rotateUp15:
            buildRotated(width: width, height: band, angleDegrees: 15)
            return decodeGray(temp, width: width, height: band, reader: fullReader)
        case .rotateDown15:
            buildRotated(width: width, height: band, angleDegrees: -15)
            return decodeGray(temp, width: width, height: band, reader: fullReader)
        case .rotateUp30:
            buildRotated(width: width, height: band, angleDegrees: 30)
            return decodeGray(temp, width: width, height: band, reader: fullReader)
        case .rotateDown30:
            buildRotated(width: width, height: band, angleDegrees: -30)
            return decodeGray(temp, width: width, height: band, reader: fullReader)
        case .primary:
            if temp.count != size { temp = [UInt8](repeating: 0, count: size) }
            return decodeGray(enhanced, width: width, height: band, reader: primaryReader)
        }
    }

    /// 将源帧的指定横向带按 2%~98% 分位做线性对比度拉伸，写入 enhanced。
    private func stretchBand(width: Int, top: Int, band: Int) {
        let size = width * band
        for i in 0..<256 { histogram[i] = 0 }

        frame.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            histogram.withUnsafeMutableBufferPointer { hist in
                for y in 0..<band {
                    let row = base.advanced(by: (top + y) * width)
                    for x in 0..<width {
                        hist[Int(row[x])] += 1
                    }
                }
            }
        }

        let p2 = size * 2 / 100
        let p98 = size * 98 / 100
        var cum = 0
        var lo = 0
        var hi = 255
        var loSet = false
        for i in 0...255 {
            cum += histogram[i]
            if !loSet && cum >= p2 {
                lo = i
                loSet = true
            }
            if cum >= p98 {
                hi = i
                break
            }
        }
        if hi - lo < 16 {
            lo = 0
            hi = 255
        }
        let range = max(hi - lo, 1)
        for i in 0...255 {
            let value = (i - lo) * 255 / range
            lut[i] = UInt8(value < 0 ? 0 : (value > 255 ? 255 : value))
        }

        enhanced.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            frame.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                lut.withUnsafeBufferPointer { l in
                    var out = 0
                    for y in 0..<band {
                        let row = srcBase.advanced(by: (top + y) * width)
                        for x in 0..<width {
                            dstBase[out] = l[Int(row[x])]
                            out += 1
                        }
                    }
                }
            }
        }
    }

    private func loadRawBand(width: Int, top: Int, band: Int) {
        let size = width * band
        if rawBand.count != size {
            rawBand = [UInt8](repeating: 0, count: size)
        }
        rawBand.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            frame.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                for y in 0..<band {
                    dstBase.advanced(by: y * width).update(from: srcBase.advanced(by: (top + y) * width), count: width)
                }
            }
        }
    }

    /// 行局部背景归一化：每行用窗口均值估计局部底色，输出 128 + (像素 - 局部均值) * 2
    private func buildLocalContrast(width: Int, height: Int) {
        let size = width * height
        if temp.count != size {
            temp = [UInt8](repeating: 0, count: size)
        }
        if prefix.count != width + 1 {
            prefix = [Int](repeating: 0, count: width + 1)
        }
        let radius = 24
        temp.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            rawBand.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                prefix.withUnsafeMutableBufferPointer { p in
                    for y in 0..<height {
                        let row = y * width
                        p[0] = 0
                        for x in 0..<width {
                            p[x + 1] = p[x] + Int(srcBase[row + x])
                        }
                        for x in 0..<width {
                            let left = max(0, x - radius)
                            let right = min(width - 1, x + radius)
                            let mean = (p[right + 1] - p[left]) / (right - left + 1)
                            let value = 128 + (Int(srcBase[row + x]) - mean) * 2
                            dstBase[row + x] = UInt8(value < 0 ? 0 : (value > 255 ? 255 : value))
                        }
                    }
                }
            }
        }
    }

    /// 横向反锐化：128 + (center - avg3) * 3，增强横向边缘
    private func buildHorizontalSharpen(width: Int, height: Int) {
        let size = width * height
        if temp.count != size {
            temp = [UInt8](repeating: 0, count: size)
        }
        temp.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            enhanced.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                for y in 0..<height {
                    let row = y * width
                    for x in 0..<width {
                        let left = Int(srcBase[row + max(0, x - 1)])
                        let center = Int(srcBase[row + x])
                        let right = Int(srcBase[row + min(width - 1, x + 1)])
                        let avg = (left + center + right) / 3
                        let value = 128 + (center - avg) * 3
                        dstBase[row + x] = UInt8(value < 0 ? 0 : (value > 255 ? 255 : value))
                    }
                }
            }
        }
    }

    /// 旋转图像（最近邻采样、空白填白色），用于面单倾斜较大时把条码转回水平
    private func buildRotated(width: Int, height: Int, angleDegrees: Float) {
        let size = width * height
        if temp.count != size {
            temp = [UInt8](repeating: 255, count: size)
        }
        let rad = angleDegrees * Float.pi / 180.0
        let c = cosf(rad)
        let s = sinf(rad)
        let cx = Float(width - 1) * 0.5
        let cy = Float(height - 1) * 0.5

        temp.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            for i in 0..<size { dstBase[i] = 255 }
            enhanced.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                for y in 0..<height {
                    let dy = Float(y) - cy
                    let row = y * width
                    for x in 0..<width {
                        let dx = Float(x) - cx
                        let sx = c * dx + s * dy + cx
                        let sy = -s * dx + c * dy + cy
                        let ix = Int(sx.rounded())
                        let iy = Int(sy.rounded())
                        if ix >= 0, ix < width, iy >= 0, iy < height {
                            dstBase[row + x] = srcBase[iy * width + ix]
                        }
                    }
                }
            }
        }
    }

    private func decodeGray(_ buffer: [UInt8], width: Int, height: Int, reader: ZXIBarcodeReader) -> String? {
        guard width > 0, height > 0, buffer.count >= width * height else { return nil }
        let data = Data(buffer)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(width: width,
                                    height: height,
                                    bitsPerComponent: 8,
                                    bitsPerPixel: 8,
                                    bytesPerRow: width,
                                    space: grayColorSpace,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                    provider: provider,
                                    decode: nil,
                                    shouldInterpolate: false,
                                    intent: .defaultIntent) else {
            return nil
        }
        guard let results = try? reader.read(cgImage),
              let first = results.first else {
            return nil
        }
        let text = first.text
        return text.isEmpty ? nil : text
    }
}
