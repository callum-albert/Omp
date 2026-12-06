import AppKit
import CefKit
import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Serves PDF pages and QuickLook thumbnails to the sidebar page, so the
/// Chromium document can preview formats Chromium cannot render itself.
enum PreviewScheme {
    static func response(for request: CefSchemeRequest) async -> CefSchemeResponse? {
        guard let url = request.url, url.scheme == "omp", url.host == "reader" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        switch url.path {
        case "/pdfpage":
            guard let path = value("path"), let page = Int(value("page") ?? "0") else { return .notFound() }
            let rendered = await Task.detached(priority: .userInitiated) { pdfPage(path: path, index: page) }.value
            guard let data = rendered else { return .notFound() }
            return CefSchemeResponse(headers: ["Cache-Control": "private, max-age=600"], mimeType: "image/png", body: data)
        case "/thumbnail":
            guard let path = value("path") else { return .notFound() }
            if let data = await thumbnail(path: path) {
                return CefSchemeResponse(headers: ["Cache-Control": "private, max-age=600"], mimeType: "image/png", body: data)
            }
            return .notFound()
        default:
            return nil
        }
    }

    private static let pageCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 100
        return cache
    }()

    static func pdfPage(path: String, index: Int) -> Data? {
        let url = URL(fileURLWithPath: path)
        let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = "\(path):\(attributes?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(attributes?.fileSize ?? 0):\(index)" as NSString
        if let cached = pageCache.object(forKey: key) { return cached as Data }
        guard let document = CGPDFDocument(url as CFURL), index >= 0, index < document.numberOfPages,
              let page = document.page(at: index + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let rotated = abs(page.rotationAngle) % 180 == 90
        let source = rotated ? CGSize(width: box.height, height: box.width) : box.size
        let scale = min(980 / source.width, 1380 / source.height, 2.5)
        let width = max(1, Int((source.width * scale).rounded()))
        let height = max(1, Int((source.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        guard let data = pngData(image) else { return nil }
        pageCache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }

    private static func thumbnail(path: String) async -> Data? {
        let url = URL(fileURLWithPath: path)
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 980, height: 1380), scale: 1,
            representationTypes: .thumbnail)
        do {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            return pngData(representation.cgImage)
        } catch {
            return nil
        }
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
