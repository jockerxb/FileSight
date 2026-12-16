import AppKit
import SearchCore
import XCTest
@testable import QianLiYan

final class PreviewQualityTests: XCTestCase {
    func testSizeTracksWindowAndBackingScale() {
        let small = PreviewImages.limits(size: CGSize(width: 320, height: 510), scale: 2)
        XCTAssertEqual(small.nearby, 510)
        XCTAssertEqual(small.displayed, 1020)
        let large = PreviewImages.limits(size: CGSize(width: 680, height: 510), scale: 2)
        XCTAssertEqual(large.nearby, 680)
        XCTAssertEqual(large.displayed, 1360)
        XCTAssertEqual(PreviewImages.limits(size: CGSize(width: 680, height: 510), scale: 1).displayed, 680)
    }

    func testSharpFrameMatchesPreviousDecodeAndCancellation() throws {
        try check(width: 2050)
        try check(width: 963)
    }

    private func check(width: Int) throws {
        let dir = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("fine.png")
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: width * 2 / 3,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let pixels = try XCTUnwrap(rep.bitmapData)
        for row in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let offset = row * rep.bytesPerRow + x * 4
                pixels[offset] = UInt8(truncatingIfNeeded: x * 71)
                pixels[offset+1] = UInt8(truncatingIfNeeded: row * 17)
                pixels[offset+2] = 0
                pixels[offset+3] = 255
            }
        }
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let expected = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1360,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertNotNil(LocalFiles.authorizedFile(at: url.path, roots: [dir.path]))
        let images = PreviewImages()
        let size = CGSize(width: 680, height: 510)
        images.prepare(current: "", neighbors: [url.path], roots: [dir.path], size: size, scale: 2, displayed: nil) { _ in XCTFail() }
        let loaded = expectation(description: "neighbour")
        let deadline = Date().addingTimeInterval(2.9)
        func poll() {
            if images.image(for: url.path, metadata: info) != nil { loaded.fulfill() }
            else if Date() < deadline { DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { poll() } }
        }
        poll()
        wait(for: [loaded], timeout: 3)
        let quick = try XCTUnwrap(images.image(for: url.path, metadata: info))
        XCTAssertEqual(quick.width, 680)
        let ready = expectation(description: "refine")
        images.prepare(current: url.path, neighbors: [], roots: [dir.path], size: size, scale: 2, displayed: quick) { full in
            XCTAssertEqual(full?.width, expected.width)
            XCTAssertEqual(full?.height, expected.height)
            guard let full else { ready.fulfill(); return }
            func rgba(_ image: CGImage) -> Data {
                var pixels = Data(count: image.width * image.height * 4)
                pixels.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
                    let context = CGContext(data: buf.baseAddress, width: image.width, height: image.height,
                        bitsPerComponent: 8, bytesPerRow: 4 * image.width, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                return pixels
            }
            XCTAssertEqual(rgba(full), rgba(expected))
            ready.fulfill()
        }
        wait(for: [ready], timeout: 3)
        images.prepare(current: url.path, neighbors: [], roots: [dir.path], size: size, scale: 2, displayed: quick) { _ in XCTFail("stale") }
        images.clear()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(images.image(for: url.path, metadata: info))
    }
}
