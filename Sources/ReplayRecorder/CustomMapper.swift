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

import UIKit
import Foundation

/// What kind of text a custom mapper passes to the SDK. The mapper passes the text as it is, and the SDK masks it
/// according to your privacy configuration.
///
/// Choose the kind carefully: text passed as `static` is shown unless the configuration masks all text. When in
/// doubt, choose a stricter kind.
public enum ReplayTextKind: Sendable {
    /// Display text such as a title or a label. Masked only when all text is masked.
    case `static`
    /// A value the user entered. Masked when inputs are masked.
    case input
    /// Sensitive input such as a password, card number or e-mail address. Always masked.
    case sensitiveInput
    /// A selectable option, such as a picker row. Masked like an input.
    case option
}

/// A rectangle in the mapped view's own coordinates, in points: `(0, 0)` is the view's top-left corner.
public struct ReplayBounds: Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Describes a custom view to the replay. The SDK creates it and passes it to your mapper. Shapes are drawn in the
/// order you add them, and text and images are masked according to your privacy configuration.
@MainActor
public final class ReplayMapperContext {
    private let ctx: MapperContext
    /// The mapped view's own bounds, starting at `(0, 0)`. To fill the view, call `shape(bounds: context.bounds)`.
    public var bounds: ReplayBounds {
        ReplayBounds(x: 0, y: 0, width: Int(exactly: ctx.width.rounded()) ?? 0, height: Int(exactly: ctx.height.rounded()) ?? 0)
    }

    private var slot = 0

    @_spi(Engine) public private(set) var built: [Wireframe] = []

    @_spi(Engine) public init(context: MapperContext) {
        self.ctx = context
    }

    private func nextId() -> Int { ctx.id(for: "custom:\(slotIndex())") }
    private func slotIndex() -> Int { defer { slot += 1 }; return slot }

    /// Adds a rectangle, with an optional fill color and corner radius.
    public func shape(bounds: ReplayBounds, color: UIColor? = nil, cornerRadius: Int? = nil) {
        built.append(.shape(ShapeWireframe(
            id: nextId(),
            x: ctx.x + Double(bounds.x), y: ctx.y + Double(bounds.y),
            width: Double(bounds.width), height: Double(bounds.height),
            backgroundColor: color?.replayHexRGBA,
            cornerRadius: cornerRadius.map(Double.init)
        )))
    }

    /// Adds text. Pass it unmasked together with its `kind`; the SDK masks it according to your privacy configuration.
    public func text(
        bounds: ReplayBounds,
        text: String,
        kind: ReplayTextKind,
        color: UIColor? = nil,
        size: Int? = nil
    ) {
        let internalKind = kind.internalKind
        built.append(.text(TextWireframe(
            id: nextId(),
            x: ctx.x + Double(bounds.x), y: ctx.y + Double(bounds.y),
            width: Double(bounds.width), height: Double(bounds.height),
            text: ctx.maskText(text, kind: internalKind),
            textColor: color?.replayHexRGBA,
            textSize: size.map(Double.init),
            masked: ctx.isTextMasked(internalKind) ? true : nil
        )))
    }

    /// Adds an image. It is masked according to your privacy configuration, and scaled down to at most 1024 pixels
    /// on its longer side. An image that is not ready within 3 seconds is shown as not available.
    public func image(bounds: ReplayBounds, image: UIImage) {
        let id = nextId()
        let x = ctx.x + Double(bounds.x)
        let y = ctx.y + Double(bounds.y)
        let width = Double(bounds.width)
        let height = Double(bounds.height)
        let large = isLarge(image)
        if ctx.maskImage(isLarge: large) {
            built.append(.image(ImageWireframe(id: id, x: x, y: y, width: width, height: height, masked: true)))
            return
        }
        let format: ImageEncoder.Format = large ? .webp : .png
        let answer = token(of: image, slot: id, format)
        built.append(.image(ImageWireframe(
            id: id, x: x, y: y, width: width, height: height,
            resourceId: answer, mimeType: answer == nil ? nil : format.mimeType
        )))
    }

    private func token(of image: UIImage, slot: Int, _ format: ImageEncoder.Format) -> String? {
        let content = image.cgImage.flatMap(ImageEncoder.contentKey)
            .map { AnyHashable([$0, AnyHashable(image.imageOrientation.rawValue), AnyHashable(image.scale)]) }
        return ctx.encoder.token(content ?? AnyHashable(ObjectIdentifier(image)), anchor: content == nil ? image : nil,
                          slot: slot, out: ctx.resources, lazyImage: true,
                          format: format, bitmap: { ImageEncoder.bitmap(image, traits: nil) })
    }

    /// Adds a neutral box with a label, for content you can't describe.
    public func placeholder(bounds: ReplayBounds, label: String) {
        built.append(.placeholder(PlaceholderWireframe(
            id: nextId(),
            x: ctx.x + Double(bounds.x), y: ctx.y + Double(bounds.y),
            width: Double(bounds.width), height: Double(bounds.height),
            label: label
        )))
    }

    private func isLarge(_ image: UIImage) -> Bool {
        image.size.width >= 100 || image.size.height >= 100
    }
}

private extension ReplayTextKind {
    var internalKind: TextKind {
        switch self {
        case .static: return .static
        case .input: return .input
        case .sensitiveInput: return .sensitiveInput
        case .option: return .option
        }
    }
}

/// Describes one of your own `UIView` types that the SDK can't record well by itself. Custom mappers are tried before
/// the built-in ones.
@MainActor
public protocol ReplayViewMapper {
    /// The view type this mapper handles.
    var viewType: UIView.Type { get }

    /// Whether this mapper handles `view`. By default, `true` for instances of `viewType` and its subclasses. Override it
    /// for classes you can't name in code.
    func matches(_ view: UIView) -> Bool

    /// Whether this mapper describes the view and everything inside it. Default `true`. With `false`, the subviews are
    /// recorded too, on top of what the mapper adds.
    var ownsSubtree: Bool { get }

    /// Describes `view` by calling the methods of `context`.
    func map(_ view: UIView, into context: ReplayMapperContext)
}

public extension ReplayViewMapper {
    func matches(_ view: UIView) -> Bool { type(of: view) == viewType || view.isKind(of: viewType) }
    var ownsSubtree: Bool { true }
}
