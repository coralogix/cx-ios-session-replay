// Copyright 2026 Coralogix Ltd.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import SwiftUI
import UIKit
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

@available(iOS 15, *)
extension DisplayList {
    struct Bitmap {
        let image: CGImage
        let scale: CGFloat
        var tint: ResolvedColor?
        var orientation = UIImage.Orientation.up

        var uprightSize: CGSize {
            let quarter: [UIImage.Orientation] = [.left, .leftMirrored, .right, .rightMirrored]
            return quarter.contains(orientation) ? CGSize(width: image.height, height: image.width)
                : CGSize(width: image.width, height: image.height)
        }
    }

    private static let orientations: [String: UIImage.Orientation] = [
        "upMirrored": .upMirrored, "down": .down, "downMirrored": .downMirrored, "left": .left,
        "leftMirrored": .leftMirrored, "right": .right, "rightMirrored": .rightMirrored,
    ]

    static func bitmap(_ payload: Any?) -> Bitmap? {
        guard let (kind, contents) = Reflect.enumCase(Reflect.field(payload, "contents")) else { return nil }
        let scale = Reflect.field(payload, "scale") as? CGFloat ?? 1
        let image: CGImage
        if kind == "cgImage", let contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
            image = contents as! CGImage
        } else if let glyph = VectorGlyph.raster(kind, contents, scale: scale > 0 ? scale : 1,
                                                 pixels: Reflect.field(payload, "unrotatedPixelSize") as? CGSize ?? .zero) {
            image = glyph
        } else {
            return nil
        }
        return Bitmap(image: image, scale: scale > 0 ? scale : 1,
                      tint: ResolvedColor.read(Reflect.path(payload, "maskColor", "base")) ?? ResolvedColor.read(Reflect.field(payload, "maskColor")),
                      orientation: Reflect.enumCase(Reflect.field(payload, "orientation"))
                          .flatMap { orientations[$0.name] } ?? .up)
    }
}

@available(iOS 15, *)
@MainActor
enum VectorGlyph {
    private typealias Plain = @convention(c) (NSObject, Selector, CGFloat, CGSize) -> Unmanaged<CGImage>?
    private typealias With = @convention(c) (NSObject, Selector, CGFloat, CGSize, AnyObject) -> Unmanaged<CGImage>?
    private static let plain = NSSelectorFromString("rasterizeImageUsingScaleFactor:forTargetSize:")
    private static let named = NSSelectorFromString("rasterizeImageUsingScaleFactor:forTargetSize:withColorResolver:")
    private static let palette = NSSelectorFromString("rasterizeImageUsingScaleFactor:forTargetSize:withPaletteColors:")

    static func raster(_ kind: String, _ contents: Any?, scale: CGFloat, pixels: CGSize) -> CGImage? {
        let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        guard size.width > 0, size.height > 0 else { return nil }
        switch kind {
        case "vectorGlyph":
            guard let glyph = Reflect.field(contents, "glyph") as? NSObject, glyph.responds(to: plain) else { return nil }
            return unsafeBitCast(glyph.method(for: plain), to: Plain.self)(glyph, plain, scale, size)?.takeUnretainedValue()
        case "multicolorVectorGlyph":
            guard let glyph = Reflect.index(contents, 0) as? NSObject, glyph.responds(to: named) else { return nil }
            let resolver: @convention(block) (AnyObject?, AnyObject?) -> Unmanaged<CGColor>? = { _, fallback in
                guard let fallback, CFGetTypeID(fallback) == CGColor.typeID else { return nil }
                return Unmanaged.passUnretained(fallback as! CGColor)
            }
            return unsafeBitCast(glyph.method(for: named), to: With.self)(glyph, named, scale, size, resolver as AnyObject)?
                .takeUnretainedValue()
        case "hierarchicalVectorGlyph":
            guard let glyph = Reflect.index(contents, 0) as? NSObject, glyph.responds(to: palette),
                  let colors = Reflect.field(Reflect.index(contents, 1), "colors") as? [Any] else { return nil }
            let cg = colors.compactMap { ResolvedColor.read($0)?.uiColor.cgColor }
            guard cg.count == colors.count, !cg.isEmpty else { return nil }
            return unsafeBitCast(glyph.method(for: palette), to: With.self)(glyph, palette, scale, size, cg as NSArray)?
                .takeUnretainedValue()
        default:
            return nil
        }
    }
}

@available(iOS 15, *)
extension DisplayListWalk {
    func image(_ bitmap: DisplayList.Bitmap, _ box: CGRect, _ slot: String, _ ctx: MapperContext) -> [Wireframe]? {
        var bitmap = bitmap
        bitmap.tint = bitmap.tint.map { ColorMatrix.apply(mapping.filters, to: $0) }
        let round = mapping.roundedClip.flatMap { c in Self.corners(c.radii, c.rect).radius.map { (rect: c.rect, radius: $0) } }
        let place = Self.place(box, round: round, pixels: bitmap.uprightSize)
        let large = Double(bitmap.image.width) / bitmap.scale >= 100 || Double(bitmap.image.height) / bitmap.scale >= 100
        let r = place.rect
        if ctx.maskImage(isLarge: large) {
            return [.image(ImageWireframe(id: ctx.id(for: slot), x: r.minX, y: r.minY, width: r.width, height: r.height,
                                          cornerRadius: place.radius, masked: true))]
        }
        let format: ImageEncoder.Format = large ? .webp : .png
        let (image, orientation, tint) = (bitmap.image, bitmap.orientation, bitmap.tint?.uiColor)
        let rendering = (bitmap.tint?.replayHex ?? "") + "/\(orientation.rawValue)/\(format)"
        let content = ImageEncoder.contentKey(image)
        guard let id = ctx.encoder.token(ImagePixels.Key(image: content ?? AnyHashable(ObjectIdentifier(image)), rendering: rendering),
                                         anchor: content == nil ? image : nil,
                                         slot: ctx.id(for: slot), out: ctx.resources, lazyImage: true, format: format,
                                         bitmap: { ImagePixels.pixels(image, orientation, tint) })
        else { return nil }
        return [.image(ImageWireframe(id: ctx.id(for: slot), x: r.minX, y: r.minY, width: r.width, height: r.height,
                                      resourceId: id, mimeType: format.mimeType, scaleType: place.cover ? "cover" : "fill",
                                      cornerRadius: place.radius))]
    }

    static func place(_ box: CGRect, round: (rect: CGRect, radius: Double)?, pixels: CGSize)
        -> (rect: CGRect, radius: Double?, cover: Bool) {
        guard let round, box.insetBy(dx: -0.5, dy: -0.5).contains(round.rect) else { return (box, nil, false) }
        let clip = round.rect
        if near(box, clip) { return (box, round.radius, false) }
        let aspectFill = abs(box.midX - clip.midX) < 0.5 && abs(box.midY - clip.midY) < 0.5
            && (abs(box.width - clip.width) < 0.5 || abs(box.height - clip.height) < 0.5)
            && abs(box.width - box.height * pixels.width / pixels.height) < 1
        return aspectFill ? (clip, round.radius, true) : (box, nil, false)
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
}

@available(iOS 15, *)
enum ImagePixels {
    struct Key: Hashable {
        let image: AnyHashable
        let rendering: String
    }

    nonisolated static func pixels(_ cg: CGImage, _ orientation: UIImage.Orientation, _ tint: UIColor?) -> CGImage? {
        let image = UIImage(cgImage: cg, scale: 1, orientation: orientation)
        guard let tint else { return ImageEncoder.bitmap(image, traits: nil) }
        let pixels = ImageEncoder.cappedSize(Int(image.size.width), Int(image.size.height))
        return ImageEncoder.render(pixels: pixels, points: image.size, opaque: false, traits: nil) { rect in
            image.draw(in: rect)
            tint.setFill()
            UIRectFillUsingBlendMode(rect, .sourceIn)
        }
    }
}

@available(iOS 15, *)
extension ResolvedColor {
    var uiColor: UIColor { UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(opacity)) }
}
