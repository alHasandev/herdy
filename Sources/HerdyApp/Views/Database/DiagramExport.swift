import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import libwebp

enum DiagramExportFormat: String, CaseIterable, Identifiable {
    case png, jpg, webp, pdf
    case markdown = "md"

    var id: Self { self }

    var title: String {
        switch self {
        case .png: "PNG"
        case .jpg: "JPG"
        case .webp: "WebP"
        case .pdf: "PDF"
        case .markdown: "Markdown (Mermaid)"
        }
    }

    var contentType: UTType {
        switch self {
        case .png: .png
        case .jpg: .jpeg
        case .webp: .webP
        case .pdf: .pdf
        case .markdown: UTType(filenameExtension: rawValue, conformingTo: .plainText) ?? .plainText
        }
    }
}

@MainActor
enum DiagramExport {
    static func render(_ content: some View, as format: DiagramExportFormat, size: CGSize) throws -> Data {
        let renderer = ImageRenderer(content: content)
        renderer.isOpaque = true
        if format == .pdf {
            return try pdf(renderer)
        }

        // Bound raster memory and stay within WebP's dimension limit for large schemas.
        renderer.scale = min(2, 16_000 / max(size.width, size.height), sqrt(16_000_000 / (size.width * size.height)))
        guard let image = renderer.cgImage else { throw ExportError.renderFailed }
        if format == .webp {
            return try webp(image)
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.contentType.identifier as CFString, 1, nil) else {
            throw ExportError.encodingFailed(format)
        }
        let options = format == .jpg ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encodingFailed(format) }
        return data as Data
    }

    private static func pdf(_ renderer: ImageRenderer<some View>) throws -> Data {
        let data = NSMutableData()
        renderer.render { size, draw in
            // Keep the PDF page within the 200-inch limit of common PDF viewers.
            let scale = min(1, 14_400 / max(size.width, size.height))
            var page = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
            guard let consumer = CGDataConsumer(data: data),
                  let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return }
            context.beginPDFPage(nil)
            context.scaleBy(x: scale, y: scale)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        guard data.length > 0 else { throw ExportError.encodingFailed(.pdf) }
        return data as Data
    }

    private static func webp(_ image: CGImage) throws -> Data {
        let stride = image.width * 4
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: stride,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixels = context.data else { throw ExportError.encodingFailed(.webp) }

        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var encoded: UnsafeMutablePointer<UInt8>?
        let count = WebPEncodeLosslessRGBA(
            pixels.assumingMemoryBound(to: UInt8.self),
            Int32(image.width), Int32(image.height), Int32(stride), &encoded
        )
        guard count > 0, let encoded else { throw ExportError.encodingFailed(.webp) }
        return Data(bytesNoCopy: encoded, count: count, deallocator: .custom { buffer, _ in WebPFree(buffer) })
    }

    private enum ExportError: LocalizedError {
        case renderFailed
        case encodingFailed(DiagramExportFormat)

        var errorDescription: String? {
            switch self {
            case .renderFailed: "The diagram could not be rendered."
            case .encodingFailed(let format): "The diagram could not be saved as \(format.title)."
            }
        }
    }
}
