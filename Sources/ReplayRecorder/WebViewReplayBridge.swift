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

import Foundation
import WebKit

@MainActor
@_spi(Plugin) public final class WebViewReplayBridge: SlotSnapshotSource {

    private let recorder: @MainActor () -> Recorder?
    private let register: @MainActor (String, SlotSnapshotSource?) -> Void
    private let listen: @MainActor (ObjectIdentifier, @escaping @MainActor () -> Void) -> Void
    private let evaluator: (WKWebView, String, @escaping @MainActor @Sendable (Any?, Error?) -> Void) -> Void
    private let snapshotTimeoutMillis: Int

    private var attached: [String: WeakWebView] = [:]
    private let dispatch: (@escaping () -> Void) -> Void

    package nonisolated static let parseQueue = DispatchQueue(label: "com.coralogix.sessionreplay.webview-parse")
    package nonisolated static func parseOnQueue(_ work: @escaping () -> Void) {
        nonisolated(unsafe) let work = work
        parseQueue.async { work() }
    }

    static let resyncScript = "(function(){try{if(window.__cxResync)window.__cxResync();}catch(e){}})()"

    private static let handlerName = "CxReplay"
    private static let scriptMarker = "/* CxReplay bridge shim */"

    @_spi(Plugin) public convenience init(currentRecorder: @escaping () -> Recorder?) {
        nonisolated(unsafe) let currentRecorder = currentRecorder
        let current: @MainActor () -> Recorder? = { currentRecorder() }
        self.init(
            recorder: current,
            register: { current()?.registerSlotSnapshotSource(slotId: $0, source: $1) },
            listen: { current()?.addCaptureStartListener(key: $0, $1) },
            dispatch: Self.parseOnQueue)
    }

    @_spi(Plugin) public convenience init(recorder: Recorder) {
        self.init(currentRecorder: { [weak recorder] in recorder })
    }

    package init(
        recorder: @escaping @MainActor () -> Recorder?,
        register: @escaping @MainActor (String, SlotSnapshotSource?) -> Void,
        listen: @escaping @MainActor (ObjectIdentifier, @escaping @MainActor () -> Void) -> Void,
        evaluator: @escaping (WKWebView, String, @escaping @MainActor @Sendable (Any?, Error?) -> Void) -> Void
            = { web, js, done in web.evaluateJavaScript(js, completionHandler: done) },
        snapshotTimeoutMillis: Int = 1000,
        dispatch: @escaping (@escaping () -> Void) -> Void = { $0() }
    ) {
        self.recorder = recorder
        self.register = register
        self.listen = listen
        self.dispatch = dispatch
        self.evaluator = evaluator
        self.snapshotTimeoutMillis = snapshotTimeoutMillis
    }

    public func attach(to webView: WKWebView) {
        let controller = webView.configuration.userContentController

        let slotId = SlotIds.of(webView)
        attached[slotId] = WeakWebView(webView)
        let evaluator = self.evaluator
        let gate = SlotGate.of(webView)
        gate.watchesBlocked = true
        gate.requestKeyframe = { [weak webView] in
            if let webView { evaluator(webView, Self.resyncScript) { _, _ in } }
        }
        register(slotId, self)
        listenForCaptureStart()

        let current = recorder()
        let config = current?.engine.installedPrivacy ?? PrivacyConfig()
        let masked = Self.textMasked(webView, beside: true, tag: current?.maskTagName())
        controller.removeScriptMessageHandler(forName: Self.handlerName)
        controller.add(SlotMessageHandler(recorder: recorder, dispatch: dispatch, webView: webView, textMasked: masked,
                                          maskText: { Self.inject($0, Self.literal(config, textMasked: true), live: true) }),
                       name: Self.handlerName)
        Self.inject(webView, Self.literal(config, textMasked: masked), live: false)
    }

    fileprivate static func inject(_ webView: WKWebView, _ literal: String, live: Bool) {
        let controller = webView.configuration.userContentController
        let appOwned = controller.userScripts.filter { !$0.source.contains(scriptMarker) }
        controller.removeAllUserScripts()
        appOwned.forEach { controller.addUserScript($0) }
        controller.addUserScript(WKUserScript(source: shimSource(literal), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        guard live else { return }
        webView.evaluateJavaScript("(function(){try{if(window.__cxSetPrivacy)window.__cxSetPrivacy('\(literal)');"
            + "if(window.__cxResync)window.__cxResync();}catch(e){}})()") { _, _ in }
    }

    public func reregisterSlots() {
        listenForCaptureStart()
        for (slotId, entry) in attached {
            if entry.view != nil {
                register(slotId, self)
            } else {
                attached[slotId] = nil
                register(slotId, nil)
            }
        }
    }

    func resync() {
        for entry in attached.values {
            guard let webView = entry.view else { continue }
            evaluator(webView, Self.resyncScript) { _, _ in }
        }
    }

    private func listenForCaptureStart() {
        listen(ObjectIdentifier(self)) { [weak self] in self?.resync() }
    }

    public func snapshot(slotId: String, completion: @escaping (SlotSnapshot?) -> Void) {
        guard let webView = attached[slotId]?.view else { completion(nil); return }
        let pull = SnapshotPull(completion)
        let deliverTimeout: @MainActor () -> Void = { pull.deliver(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(snapshotTimeoutMillis)) {
            MainActor.assumeIsolated { deliverTimeout() }
        }
        evaluator(webView, Self.snapshotJS) { raw, _ in
            pull.deliver(Self.parseSnapshot(raw as? String))
        }
    }

    static func parseSnapshot(_ raw: String?) -> SlotSnapshot? {
        guard let raw, raw != "null" else { return nil }
        guard let root = try? JSONValue(parsing: raw), case .object(let obj) = root else { return nil }
        guard case .array(let records)? = obj["records"] else { return nil }
        guard let readTime = obj["readTime"].flatMap(readTimeMillis) else { return nil }
        return SlotSnapshot(format: "rrweb", records: records, readTimeMillis: readTime)
    }

    nonisolated static func readTimeMillis(_ value: JSONValue) -> Int? {
        switch value {
        case .int(let i): return i
        case .double(let d): return intMillis(d)
        case .string(let s): return Double(s).flatMap(intMillis)
        default: return nil
        }
    }

    nonisolated private static func intMillis(_ d: Double) -> Int? {
        Int(exactly: d.rounded(.towardZero))
    }

    nonisolated static func skim(_ body: String) -> (type: JSONValue?, timestamp: JSONValue?)? {
        typealias Skimmed = (type: JSONValue?, timestamp: JSONValue?)
        func read<T: FixedWidthInteger>(_ b: UnsafeBufferPointer<T>, _ decode: (UnsafeBufferPointer<T>) -> String) -> Skimmed? {
            guard let (type, timestamp) = scanTop(b) else { return nil }
            func value(_ r: Range<Int>?) -> JSONValue? {
                r.flatMap { try? JSONValue(parsing: decode(UnsafeBufferPointer(rebasing: b[$0]))) }
            }
            return (value(type), value(timestamp))
        }
        if let hit = body.utf8.withContiguousStorageIfAvailable({ read($0) { String(decoding: $0, as: UTF8.self) } }) {
            return hit
        }
        let cf = body as CFString
        let length = CFStringGetLength(cf)
        if let chars = CFStringGetCharactersPtr(cf) {
            return read(UnsafeBufferPointer(start: chars, count: length)) { String(decoding: $0, as: UTF16.self) }
        }
        var copy = body
        return copy.withUTF8 { read($0) { String(decoding: $0, as: UTF8.self) } }
    }

    nonisolated private static func scanTop<T: FixedWidthInteger>(_ b: UnsafeBufferPointer<T>)
        -> (type: Range<Int>?, timestamp: Range<Int>?)? {
        let n = b.count
        var i = 0
        func skipSpace() { while i < n, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D { i += 1 } }
        func skipString() {
            i += 1
            while i < n, b[i] != 0x22 { i += b[i] == 0x5C ? 2 : 1 }
            i = min(i + 1, n)
        }
        func skipValue() {
            var depth = 0
            while i < n {
                switch b[i] {
                case 0x22: skipString(); if depth == 0 { return }; continue
                case 0x7B, 0x5B: depth += 1
                case 0x7D, 0x5D: if depth == 0 { return }; depth -= 1; if depth == 0 { i += 1; return }
                case 0x2C, 0x20, 0x09, 0x0A, 0x0D: if depth == 0 { return }
                default: break
                }
                i += 1
            }
        }
        func isKey(_ start: Int, _ name: StaticString) -> Bool {
            let count = name.utf8CodeUnitCount
            guard i - start == count + 2 else { return false }
            for k in 0..<count where b[start + 1 + k] != T(name.utf8Start[k]) { return false }
            return true
        }
        skipSpace()
        guard i < n, b[i] == 0x7B else { return nil }
        i += 1
        var type: Range<Int>?, timestamp: Range<Int>?
        while i < n {
            skipSpace()
            guard i < n, b[i] == 0x22 else { break }
            let key = i
            skipString()
            let isType = isKey(key, "type"), isTimestamp = isKey(key, "timestamp")
            skipSpace()
            guard i < n, b[i] == 0x3A else { break }
            i += 1
            skipSpace()
            let start = i
            skipValue()
            if isType, type == nil { type = start..<i }
            if isTimestamp, timestamp == nil { timestamp = start..<i }
            skipSpace()
            guard i < n, b[i] == 0x2C else { break }
            i += 1
        }
        return (type, timestamp)
    }

    private static let snapshotJS =
        "(function(){try{var r=window.__cxScreenshot?window.__cxScreenshot():null;"
        + "return r?JSON.stringify(r):null;}catch(e){return null;}})()"

    private static func shimSource(_ literal: String) -> String {
        """
        \(scriptMarker)
        (function () {
          var config = '\(literal)';
          window.CxReplay = {
            privacyConfig: function () { return config; },
            emit: function (json) { window.webkit.messageHandlers.\(handlerName).postMessage(json); }
          };
          window.__cxSetPrivacy = function (c) { config = c; };
        })();
        """
    }

    fileprivate static func literal(_ config: PrivacyConfig, textMasked: Bool) -> String {
        "{\"text\":\"\(wire(textMasked ? .maskAll : config.text))\",\"image\":\"\(wire(config.image))\",\"touch\":\"\(wire(config.touch))\"}"
    }

    fileprivate static func textMasked(_ webView: WKWebView, beside: Bool, tag: String?) -> Bool {
        let marked: (UIView) -> Bool = { $0.replayMasked || $0.hasRumMaskTag(tag) }
        return sequence(first: webView as UIView, next: \.superview).contains(where: marked) || beside && covered(webView, marked)
    }

    fileprivate static func covered(_ webView: WKWebView, _ marked: (UIView) -> Bool) -> Bool {
        var root: UIView = webView
        while let up = root.superview { root = up }
        let centre = webView.convert(CGPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: root)
        func hit(_ v: UIView) -> Bool {
            v !== webView && (marked(v) && v.convert(v.bounds, to: root).contains(centre) || v.subviews.contains(where: hit))
        }
        return hit(root)
    }

    private static func wire(_ text: TextPrivacy) -> String {
        switch text {
        case .sensitiveInputsOnly: return "SENSITIVE_INPUTS_ONLY"
        case .maskAllInputs: return "MASK_ALL_INPUTS"
        case .maskAll: return "MASK_ALL"
        }
    }
    private static func wire(_ image: ImagePrivacy) -> String {
        switch image {
        case .maskNone: return "MASK_NONE"
        case .maskLargeOnly: return "MASK_LARGE_ONLY"
        case .maskAll: return "MASK_ALL"
        }
    }
    private static func wire(_ touch: TouchPrivacy) -> String {
        switch touch {
        case .show: return "SHOW"
        case .hide: return "HIDE"
        }
    }
}

@MainActor
private final class WeakWebView {
    weak var view: WKWebView?
    init(_ view: WKWebView) { self.view = view }
}

@MainActor
private final class SnapshotPull {
    private var delivered = false
    private let completion: (SlotSnapshot?) -> Void
    init(_ completion: @escaping (SlotSnapshot?) -> Void) { self.completion = completion }
    func deliver(_ result: SlotSnapshot?) {
        guard !delivered else { return }
        delivered = true
        completion(result)
    }
}

private final class SlotMessageHandler: NSObject, WKScriptMessageHandler {
    private let recorder: @MainActor () -> Recorder?
    private let dispatch: (@escaping () -> Void) -> Void
    private weak var webView: WKWebView?
    private var textMasked: Bool
    private let maskText: @MainActor (WKWebView) -> Void
    private var awaitingRestart = false
    private var coveredBlocked = false

    init(recorder: @escaping @MainActor () -> Recorder?,
         dispatch: @escaping (@escaping () -> Void) -> Void,
         webView: WKWebView,
         textMasked: Bool,
         maskText: @escaping @MainActor (WKWebView) -> Void) {
        self.recorder = recorder
        self.dispatch = dispatch
        self.webView = webView
        self.textMasked = textMasked
        self.maskText = maskText
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let recorder = recorder(), !recorder.isClosed, recorder.engine.isCapturing else { return }
            guard let webView else { return }
            guard let json = message.body as? String else { return }
            guard let (type, timestamp) = WebViewReplayBridge.skim(json) else { return }
            let meta = type.flatMap(WebViewReplayBridge.readTimeMillis) == 4
            if meta {
                awaitingRestart = false
                coveredBlocked = WebViewReplayBridge.covered(webView, \.replayBlocked)
            }
            let gate = SlotGate.of(webView)
            guard !coveredBlocked else { return }
            guard !sequence(first: webView as UIView, next: \.superview).contains(where: \.replayBlocked)
            else { gate.droppedWhileBlocked = true; return }
            if !textMasked, WebViewReplayBridge.textMasked(webView, beside: meta, tag: recorder.maskTagName()) {
                textMasked = true
                awaitingRestart = true
                maskText(webView)
            }
            guard !awaitingRestart else { return }
            if let ts = timestamp.flatMap(WebViewReplayBridge.readTimeMillis),
               recorder.engine.wasOff(atWallMillis: ts) { return }

            let admitted = gate.admit(json, type: type, format: "rrweb")
            guard !admitted.isEmpty else { return }
            let slotId = SlotIds.of(webView)
            let engine = recorder.engine
            dispatch {
                for raw in admitted {
                    guard let record = try? JSONValue(parsing: raw), case .object = record else { continue }
                    engine.emitSlotRecord(slotId: slotId, format: "rrweb", record: record)
                }
            }
        }
    }
}
