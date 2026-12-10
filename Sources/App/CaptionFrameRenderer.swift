import CoreVideo
import Foundation
import UIKit

/// Draws one Arabic caption line into a pixel buffer so Picture in Picture can display it.
enum CaptionFrameRenderer {
    static let size = CGSize(width: 720, height: 200)

    static func pixelBuffer(text: String, size: CGSize = CaptionFrameRenderer.size) -> CVPixelBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault,
                                         Int(size.width),
                                         Int(size.height),
                                         kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary,
                                         &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                      width: Int(size.width),
                                      height: Int(size.height),
                                      bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return nil
        }

        context.setFillColor(UIColor.black.withAlphaComponent(0.62).cgColor)
        context.fill(CGRect(origin: .zero, size: size))

        UIGraphicsPushContext(context)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.baseWritingDirection = .rightToLeft
        paragraph.lineBreakMode = .byWordWrapping

        let attributed = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 46, weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph
        ])

        let bounding = attributed.boundingRect(with: CGSize(width: size.width - 48, height: size.height - 24),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading],
                                               context: nil)
        let rect = CGRect(x: 24,
                          y: max(12, (size.height - bounding.height) / 2),
                          width: size.width - 48,
                          height: bounding.height)
        attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

        UIGraphicsPopContext()
        return buffer
    }
}
