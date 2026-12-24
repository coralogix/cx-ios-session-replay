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

import ObjectiveC
import UIKit

private nonisolated(unsafe) var blockedKey: UInt8 = 0
private nonisolated(unsafe) var maskedKey: UInt8 = 0
private nonisolated(unsafe) var textPrivacyKey: UInt8 = 0
private nonisolated(unsafe) var imagePrivacyKey: UInt8 = 0
private nonisolated(unsafe) var inputMarkKey: UInt8 = 0
private nonisolated(unsafe) var rumOwnKey: UInt8 = 0

@_spi(Engine) public struct ReplayInputMark {
    public let kind: TextKind
    let inheritedByChildren: Bool
}

extension UIView {
    @_spi(Engine) public internal(set) var replayInputMark: ReplayInputMark? {
        get { objc_getAssociatedObject(self, &inputMarkKey) as? ReplayInputMark }
        set {
            objc_setAssociatedObject(self, &inputMarkKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if newValue != nil { RumMaskTag.tag(self) }
        }
    }
}

public extension UIView {
    /// Replaces this view and everything inside it with a placeholder, and records no touches inside it. Default `false`.
    var replayBlocked: Bool {
        get { (objc_getAssociatedObject(self, &blockedKey) as? Bool) ?? false }
        set {
            objc_setAssociatedObject(self, &blockedKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if newValue { RumMaskTag.tag(self) }
        }
    }

    /// Masks all text in this view and everything inside it, except where `replayTextPrivacy` sets another level, on this
    /// view or inside it. Images still follow the privacy configuration. `false` does not reveal anything. Default `false`.
    ///
    /// Coralogix RUM also masks the tap text of views masked this way, and keeps doing so after you set `false`.
    var replayMasked: Bool {
        get { (objc_getAssociatedObject(self, &maskedKey) as? Bool) ?? false }
        set {
            objc_setAssociatedObject(self, &maskedKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if newValue { RumMaskTag.tag(self) }
        }
    }

    /// The text privacy level for this view and everything inside it. `nil`, the default, inherits it.
    var replayTextPrivacy: TextPrivacy? {
        get { objc_getAssociatedObject(self, &textPrivacyKey) as? TextPrivacy }
        set {
            objc_setAssociatedObject(self, &textPrivacyKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if newValue == .maskAll { RumMaskTag.tag(self) }
        }
    }

    /// The image privacy level for this view and everything inside it. `nil`, the default, inherits it.
    var replayImagePrivacy: ImagePrivacy? {
        get { objc_getAssociatedObject(self, &imagePrivacyKey) as? ImagePrivacy }
        set { objc_setAssociatedObject(self, &imagePrivacyKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Treats this view's text as a user input, so it is masked whenever inputs are masked. Use it for a label that shows
    /// what the user entered or chose, such as the value of a stepper or a slider. It can only add masking.
    ///
    /// - Parameter inheritedByChildren: Pass `false` to mark this view only. By default its subviews are marked too.
    func replayMarkAsInput(inheritedByChildren: Bool = true) {
        replayInputMark = ReplayInputMark(kind: .input, inheritedByChildren: inheritedByChildren)
    }

    /// Treats this view's text as sensitive input, which is always masked. It can only add masking.
    ///
    /// - Parameter inheritedByChildren: Pass `false` to mark this view only. By default its subviews are marked too.
    func replayMarkAsSensitiveInput(inheritedByChildren: Bool = true) {
        replayInputMark = ReplayInputMark(kind: .sensitiveInput, inheritedByChildren: inheritedByChildren)
    }

    /// Removes an input or sensitive input mark. Call it when you reuse a view, for example a label in a recycled table
    /// view cell.
    func replayClearInputMark() {
        replayInputMark = nil
    }
}

extension UIView {
    package func hasRumMaskTag(_ name: String?) -> Bool {
        rawRumMaskTag(name) && !replayOwnsRumTag
    }

    fileprivate var replayOwnsRumTag: Bool {
        get { (objc_getAssociatedObject(self, &rumOwnKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &rumOwnKey, newValue ? true : nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    fileprivate func rawRumMaskTag(_ name: String?) -> Bool {
        guard let name, !name.isEmpty, responds(to: NSSelectorFromString(name)),
              let value = value(forKey: name) as? NSNumber else { return false }
        return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
    }
}

@MainActor package enum RumMaskTag {
    package static var name: String? {
        didSet {
            let early = pending.allObjects
            pending.removeAllObjects()
            if name != nil { early.forEach(tag) }
            armed()
        }
    }
    private static let pending = NSHashTable<UIView>.weakObjects()

    package static var text: TextPrivacy? { didSet { armed() } }

    package static var mappers: [ReplayViewMapper] = []

    static func tag(_ view: UIView) {
        guard view.replayMasked || view.replayBlocked || view.replayTextPrivacy == .maskAll
                || view.replayInputMark?.kind == .sensitiveInput else { return }
        set(view)
    }

    package static func sync(_ root: UIView) {
        guard let text, let name, !name.isEmpty else { return }
        _ = walk(root, text, nil, locked: false, name)
    }

    private static func armed() {
        guard text != nil, name != nil else { return SendEventSwizzle.rumObserver = nil }
        WindowSource.current().forEach(sync)
        SendEventSwizzle.rumObserver = { event in
            event.allTouches?.filter { $0.phase == .began }.compactMap(\.window).forEach(sync)
        }
    }

    private static func walk(_ view: UIView, _ inherited: TextPrivacy, _ kinds: TextKind?, locked: Bool, _ name: String) -> Bool {
        if view.replayBlocked { set(view); return true }
        let floor = locked || view.hasRumMaskTag(name) || mappers.contains { $0.matches(view) }
        let level = floor ? .maskAll : view.replayTextPrivacy ?? (view.replayMasked ? .maskAll : nil) ?? inherited
        let mark = view.replayInputMark
        let masked = PrivacyMasker(privacy: PrivacyConfig(text: level, image: .maskNone, touch: .show))
            .isTextMasked(kind: TextKind.stricter(kind(view), TextKind.stricter(kinds, mark?.kind)) ?? .static)
        if kind(view) != nil { if masked { set(view) }; return masked }
        if masked && (view.replayMasked || view.replayTextPrivacy != nil || mark != nil) { set(view) }
        var all = masked || !bearsText(view)
        let down = mark?.inheritedByChildren == true ? TextKind.stricter(kinds, mark?.kind) : kinds
        for sub in view.subviews { all = walk(sub, level, down, locked: floor, name) && all }
        for f in engine?.platformViewFloors(in: view) ?? [] { _ = walk(f.view, f.text ?? level, f.kind, locked: f.text == .maskAll, name) }
        if all && bearsText(view) { set(view) }
        return all
    }

    private static let engine = discoverReplayEngine()

    private static func kind(_ v: UIView) -> TextKind? {
        if let field = v as? UITextField { return TextMapper.fieldKind(field) }
        if v is UISegmentedControl || OptionSelectorDetector.isOptionSelector(v) { return .option }
        if let textView = v as? UITextView { return TextMapper.fieldKind(textView) }
        return v is UISearchBar ? .input : nil
    }

    private static func bearsText(_ v: UIView) -> Bool {
        v is UILabel || v is UIButton || v is UITextField || v is UITextView || v is UISearchBar
            || v is UITableViewCell || v.accessibilityLabel?.isEmpty == false
            || NSStringFromClass(type(of: v)).hasPrefix("_TtGC7SwiftUI14_UIHostingView")
    }

    private static func set(_ view: UIView) {
        guard let name, !name.isEmpty else { return pending.add(view) }
        guard !view.rawRumMaskTag(name) else { return }
        let setter = "set" + name.prefix(1).uppercased() + name.dropFirst() + ":"
        guard view.responds(to: NSSelectorFromString(setter)) else { return }
        view.setValue(true, forKey: name)
        view.replayOwnsRumTag = true
    }
}
