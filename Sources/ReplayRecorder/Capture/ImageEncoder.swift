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
import CryptoKit

@MainActor
package protocol ImageTokenPool: AnyObject {
    func holds(_ token: String) -> Bool
    func resolved(_ token: String)
}

@_spi(Engine) @_spi(Plugin) @MainActor
public final class ImageEncoder {
    @_spi(Engine) public typealias Hop = @Sendable (@escaping @Sendable () -> Void) -> Void

    public enum Format: Sendable, Equatable {
        case png, webp
        public var mimeType: String { self == .png ? "image/png" : "image/webp" }
        nonisolated public var quality: Int { self == .png ? 100 : 75 }
    }

    nonisolated(unsafe) private let worker: (@escaping @Sendable () -> Void) -> Void
    nonisolated private let main: Hop
    nonisolated(unsafe) private let clock: () -> Int
    nonisolated private let maxQueued: Int
    nonisolated private let rasterBudgetMs: Double
    nonisolated private let maxBackoffMs: Int
    nonisolated private let maxPendingBytes: Int
    package var pool: ImageTokenPool?
    package var onKept: (@MainActor () -> Void)?
    nonisolated let defersLazyImages: Bool

    private var backoff: [AnyHashable: Backoff] = [:]
    private var queue: [Job] = []
    private var denied = Set<Int>()
    private var priority = Set<Int>()
    private var rasterMs = 0.0
    private var rasterDenied: [Int: Int] = [:]
    private var rasterWaits: [Int: Int] = [:]
    private var rasterPriority = Set<Int>()
    private var seenLast: [AnyHashable: Anchor] = [:]
    private var seenNow: [AnyHashable: Anchor] = [:]
    private var deferredLast: [Int: Int] = [:]
    private var deferredNow: [Int: Int] = [:]
    private var shownLast: [Int: Token] = [:]
    private var shownNow: [Int: Token] = [:]
    private(set) var captures = 0
    private var walks = 0
    private var epoch = 0
    private var inScreenshotWalk = false
    private var tokens: [AnyHashable: Token] = [:]
    private var tokensById: [String: Token] = [:]
    private var mintedTokens = 0
    nonisolated private let known = Known()
    nonisolated private let listed = Listed()
    nonisolated private let limit = Limit()

    package nonisolated var uploaded: @Sendable (String) -> Bool {
        get { listed.check }
        set { listed.check = newValue }
    }

    package nonisolated var maxResourceBytes: Int {
        get { limit.bytes }
        set { limit.bytes = newValue }
    }

    @_spi(Engine) nonisolated public init(worker: @escaping (@escaping @Sendable () -> Void) -> Void, main: @escaping Hop,
                            clock: @escaping () -> Int, maxQueued: Int = 8, rasterBudgetMs: Double = 4,
                            maxBackoffMs: Int = 4096, defersLazyImages: Bool = false,
                            maxPendingBytes: Int = ImageEncoder.maxPendingBytes) {
        self.worker = worker
        self.main = main
        self.clock = clock
        self.maxQueued = maxQueued
        self.rasterBudgetMs = rasterBudgetMs
        self.maxBackoffMs = maxBackoffMs
        self.defersLazyImages = defersLazyImages
        self.maxPendingBytes = maxPendingBytes
    }

    @_spi(Engine) nonisolated public static func inline() -> ImageEncoder {
        ImageEncoder(worker: { $0() }, main: { $0() }, clock: { 0 }, maxQueued: .max, rasterBudgetMs: .infinity,
                     maxBackoffMs: 0)
    }

    package static func production() -> ImageEncoder {
        let queue = DispatchQueue(label: "com.coralogix.sessionreplay.image-encode", qos: .utility)
        return ImageEncoder(worker: { queue.async(execute: $0) }, main: { DispatchQueue.main.async(execute: $0) },
                            clock: { Int(ProcessInfo.processInfo.systemUptime * 1000) }, defersLazyImages: true)
    }

    @_spi(Engine) public func raster<T>(slot: Int, _ draw: () -> T?) -> T? {
        if !inScreenshotWalk {
            let turn = rasterPriority.isEmpty || rasterPriority.remove(slot) != nil
            guard turn, rasterMs < rasterBudgetMs else {
                rasterDenied[slot] = (rasterWaits[slot] ?? 0) + 1
                return nil
            }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { rasterMs += Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
        return ReplaySignposts.interval("cxsr-raster") { draw() }
    }

    func nextCapture() {
        captures += 1
        priority = denied
        denied = []
        let longest = rasterDenied.values.max()
        rasterPriority = Set(rasterDenied.filter { $0.value == longest }.keys)
        rasterWaits = rasterDenied
        rasterDenied = [:]
        rasterMs = 0
        seenLast = seenNow
        seenNow = [:]
        deferredLast = deferredNow
        deferredNow = [:]
        shownLast = shownNow
        shownNow = [:]
        expire()
    }

    @_spi(Engine) public static var onShutdown: [@MainActor () -> Void] = []

    @_spi(Engine) public static var onClose: [@MainActor (ImageEncoder) -> Void] = []
    private var closeHooksRan = false

    package func runCloseHooks() {
        guard !closeHooksRan else { return }
        closeHooksRan = true
        Self.onClose.forEach { $0(self) }
    }

    package func shutdownNow() {
        runCloseHooks()
        Self.onShutdown.forEach { $0() }
        epoch += 1
        queue.forEach { $0.skip = true }
        queue = []
        tokensById.values.forEach { $0.answer(false) }
        tokens = [:]
        tokensById = [:]
        pool = nil
        backoff = [:]
        seenLast = [:]
        seenNow = [:]
        deferredLast = [:]
        deferredNow = [:]
        shownLast = [:]
        shownNow = [:]
        denied = []
        priority = []
        rasterDenied = [:]
        rasterWaits = [:]
        rasterPriority = []
        known.removeAll()
    }

    @discardableResult
    package func forget(_ hash: String) -> [String] {
        known.remove(hash)
        for (keyed, token) in tokens where token.imageId == hash { tokens[keyed] = nil }
        let gone = tokensById.values.filter { $0.foreign && $0.imageId == hash }.map(\.id)
        for id in gone { tokensById[id] = nil }
        return gone
    }

    func screenshotWalk<T>(_ walk: () -> T) -> T {
        walks += 1
        expire()
        let outer = inScreenshotWalk
        inScreenshotWalk = true
        defer { inScreenshotWalk = outer }
        return walk()
    }

    private func send(_ hash: String, _ format: Format, _ bytes: Data, _ out: ResourceSink) {
        out.write(hash: hash, mimeType: format.mimeType, bytes: bytes)
        known.insert([hash])
    }

    nonisolated private static func encode(_ bitmap: () -> CGImage?, _ format: Format, _ known: Known,
                                           _ listed: Listed, _ maxBytes: Int) -> Outcome {
        guard var image = bitmap(),
              var id = ReplaySignposts.interval("cxsr-hash", { Self.pixelId(image, format: format) })
        else { return .failed }
        if known.contains(id) || listed.check(id) { return .encoded(id, nil) }
        return ReplaySignposts.interval("cxsr-encode") { () -> Outcome in
            guard var bytes = Self.bytes(image, as: format), format == .png || Self.isWebP(bytes)
            else { return .failed }
            while bytes.count > maxBytes, image.width > 1 || image.height > 1 {
                let s = (0.9 * Double(maxBytes) / Double(bytes.count)).squareRoot()
                let w = max(1, Int((Double(image.width) * s).rounded())), h = max(1, Int((Double(image.height) * s).rounded()))
                let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
                guard let scaled = render(pixels: (w, h), points: CGSize(width: w, height: h), opaque: opaque, traits: nil,
                                          { [image] in UIImage(cgImage: image).draw(in: $0) }),
                      let next = Self.bytes(scaled, as: format), let nextId = Self.pixelId(scaled, format: format)
                else { return .failed }
                (image, bytes, id) = (scaled, next, nextId)
            }
            if known.contains(id) || listed.check(id) { return .encoded(id, nil) }
            return .encoded(id, bytes)
        }
    }

    private func land(_ job: Job, _ outcome: Outcome) {
        guard job.epoch == epoch else { return }
        queue.removeAll { $0 === job }
        if let token = job.token { landToken(token, job, outcome) }
    }

    private func fail(_ key: AnyHashable, _ anchor: Anchor) {
        let failures = (backoff[key].flatMap { $0.anchor.matches(anchor) ? $0.failures : nil } ?? 0) + 1
        backoff[key] = Backoff(anchor: anchor, failures: failures,
                               until: clock() + min(64 << min(failures - 1, 16), maxBackoffMs))
    }

    private func expire() {
        backoff = backoff.filter { !$0.value.anchor.isDead }
        for token in tokensById.values where !token.foreign && token.job == nil && token.bytes == nil
            && (token.anchor.isDead || captures + walks - token.seen >= 2) && pool?.holds(token.id) != true {
            finish(token)
        }
    }

    private struct Keyed: Hashable {
        let key: AnyHashable
        let format: Format
    }

    nonisolated private static func isWebP(_ bytes: Data) -> Bool {
        bytes.count >= 12 && bytes.prefix(4).elementsEqual("RIFF".utf8) && bytes.dropFirst(8).prefix(4).elementsEqual("WEBP".utf8)
    }

    fileprivate struct Anchor {
        weak var object: AnyObject?
        let anchored: Bool
        init(_ object: AnyObject?) {
            self.object = object
            anchored = object != nil
        }
        var isDead: Bool { anchored && object == nil }
        func matches(_ other: Anchor) -> Bool { anchored ? object != nil && object === other.object : !other.anchored }
    }

    fileprivate final class Job: @unchecked Sendable {
        let epoch: Int
        var token: Token?
        private let lock = NSLock()
        private var skipped = false
        private var running = false
        private var pending: (@Sendable () -> CGImage?)?
        var skip: Bool {
            get { lock.withLock { skipped } }
            set { lock.withLock { skipped = newValue; if newValue, !running { pending = nil } } }
        }

        func claim() -> (@Sendable () -> CGImage?)? {
            lock.withLock {
                guard !skipped, !running, let bitmap = pending else { return nil }
                (running, pending) = (true, nil)
                return bitmap
            }
        }

        func trySkip() -> Bool {
            lock.withLock {
                guard !skipped, !running else { return false }
                (skipped, pending) = (true, nil)
                return true
            }
        }

        func load(_ bitmap: @escaping @Sendable () -> CGImage?) { lock.withLock { pending = bitmap } }

        init(epoch: Int) { self.epoch = epoch }
    }

    fileprivate final class Token {
        enum State { case pending, ready, final }
        let id: String
        let keyed: AnyHashable
        let anchor: Anchor
        var format: Format
        let slot: Int
        let order: Int
        var out: ResourceSink
        let foreign: Bool
        var replies: [(Bool) -> Void] = []
        var drawnBytes = 0
        var seen = 0
        var state = State.pending
        var job: Job?
        var imageId: String?
        var bytes: Data?
        var minting = false
        var settledInline = false
        var direct: String?

        func answer(_ ok: Bool) {
            let waiting = replies
            replies = []
            waiting.forEach { $0(ok) }
        }

        init(id: String, keyed: AnyHashable, anchor: Anchor, format: Format, slot: Int, order: Int, out: ResourceSink,
             foreign: Bool = false) {
            self.foreign = foreign
            self.id = id
            self.keyed = keyed
            self.anchor = anchor
            self.format = format
            self.slot = slot
            self.order = order
            self.out = out
        }
    }

    fileprivate struct Backoff {
        let anchor: Anchor
        let failures: Int
        let until: Int
    }

    fileprivate enum Outcome: Sendable {
        case skipped
        case failed
        case encoded(String, Data?)
    }

    fileprivate final class Known: @unchecked Sendable {
        private let lock = NSLock()
        private var ids = Set<String>()
        func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
        func insert(_ new: Set<String>) { lock.withLock { ids.formUnion(new) } }
        func remove(_ id: String) { lock.withLock { _ = ids.remove(id) } }
        func removeAll() { lock.withLock { ids = [] } }
    }

    fileprivate final class Limit: @unchecked Sendable {
        private let lock = NSLock()
        private var _bytes = 1_572_864
        var bytes: Int {
            get { lock.withLock { _bytes } }
            set { lock.withLock { _bytes = newValue } }
        }
    }

    fileprivate final class Listed: @unchecked Sendable {
        private let lock = NSLock()
        private var _check: @Sendable (String) -> Bool = { _ in false }
        var check: @Sendable (String) -> Bool {
            get { lock.withLock { _check } }
            set { lock.withLock { _check = newValue } }
        }
    }

    nonisolated static func pixelId(_ image: CGImage, format: Format) -> String? {
        let (h, stride, row) = (image.height, image.bytesPerRow, (image.width * image.bitsPerPixel + 7) / 8)
        guard h > 0, row > 0, let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= stride * (h - 1) + row else { return nil }
        var md5 = Insecure.MD5()
        md5.update(data: Data(("cxsr-img/1|\(format.mimeType)|q\(format.quality)|\(image.width)x\(h)|"
            + "\(image.bitsPerComponent)/\(image.bitsPerPixel)/\(image.bitmapInfo.rawValue)|").utf8))
        for y in 0..<h { md5.update(bufferPointer: UnsafeRawBufferPointer(start: base + y * stride, count: row)) }
        return md5.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @_spi(Engine) nonisolated public static let maxEdge = 1024

    @_spi(Engine) nonisolated public static func cappedSize(_ w: Int, _ h: Int) -> (Int, Int) {
        let longest = max(w, h)
        guard longest > maxEdge else { return (w, h) }
        let s = Double(maxEdge) / Double(longest)
        return (max(1, Int((Double(w) * s).rounded())), max(1, Int((Double(h) * s).rounded())))
    }

    @_spi(Engine) nonisolated public static func bitmap(_ image: UIImage, traits: UITraitCollection?) -> CGImage? {
        let w = Int((image.size.width * image.scale).rounded()), h = Int((image.size.height * image.scale).rounded())
        let pixels = cappedSize(w, h)
        let cg = image.cgImage
        if image.imageOrientation == .up, pixels == (w, h), let cg { return cg }
        let opaque = cg.map { [.none, .noneSkipFirst, .noneSkipLast].contains($0.alphaInfo) } ?? false
        return render(pixels, image.size, opaque, cg?.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }, traits) {
            image.draw(in: $0)
        }
    }

    @_spi(Engine) nonisolated public static func png(_ image: UIImage, traits: UITraitCollection?) -> Data? {
        bitmap(image, traits: traits).flatMap { bytes($0, as: .png) }
    }

    package nonisolated static func bytes(_ image: CGImage, as format: Format) -> Data? {
        format == .png ? UIImage(cgImage: image).pngData() : webp(image)
    }

    @_spi(Engine) nonisolated public static func renderPNG(pixels: (Int, Int), points: CGSize, opaque: Bool, traits: UITraitCollection?,
                                             _ draw: (CGRect) -> Void) -> Data? {
        render(pixels: pixels, points: points, opaque: opaque, traits: traits, draw).flatMap { bytes($0, as: .png) }
    }

    @_spi(Engine) nonisolated public static func render(pixels: (Int, Int), points: CGSize, opaque: Bool, traits: UITraitCollection?,
                                          _ draw: (CGRect) -> Void) -> CGImage? {
        render(pixels, points, opaque, nil, traits, draw)
    }

    nonisolated private static func render(_ pixels: (Int, Int), _ points: CGSize, _ opaque: Bool, _ space: CGColorSpace?,
                                           _ traits: UITraitCollection?, _ draw: (CGRect) -> Void) -> CGImage? {
        guard pixels.0 > 0, pixels.1 > 0, points.width > 0, points.height > 0 else { return nil }
        let info = (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: pixels.0, height: pixels.1, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: info)
        }
        guard let ctx = space.flatMap(context) ?? context(srgb) else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(pixels.1))
        ctx.scaleBy(x: CGFloat(pixels.0) / points.width, y: -CGFloat(pixels.1) / points.height)
        let rect = CGRect(origin: .zero, size: points)
        UIGraphicsPushContext(ctx)
        if let traits { traits.performAsCurrent { draw(rect) } } else { draw(rect) }
        UIGraphicsPopContext()
        return ctx.makeImage()
    }
}

extension ImageEncoder {
    @_spi(Engine) nonisolated public static let maxPendingBytes = 20 * 1024 * 1024

    package nonisolated static func isToken(_ id: String) -> Bool { id.hasPrefix(tokenPrefix) }
    nonisolated private static let tokenPrefix = "cxsr-token:"

    @_spi(Engine) nonisolated public static func contentKey(_ image: CGImage) -> AnyHashable? {
        guard image.bytesPerRow * image.height <= 4 << 20, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        var h = Hasher()
        h.combine(image.width); h.combine(image.height); h.combine(image.bytesPerRow)
        h.combine(image.bitsPerPixel); h.combine(image.bitmapInfo.rawValue); h.combine(image.alphaInfo.rawValue)
        h.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
        return h.finalize()
    }

    package nonisolated static func isFlutterToken(_ id: String) -> Bool { id.hasPrefix("cxsr-flutter:") }

    @_spi(Engine) public func token(_ key: AnyHashable, anchor: AnyObject?, slot: Int, out: ResourceSink, lazyImage: Bool = false,
                      format: Format = .png, drawnBytes: Int = 0,
                      bitmap: @escaping @Sendable () -> CGImage?) -> String? {
        let anchor = Anchor(anchor)
        let keyed = AnyHashable(Keyed(key: key, format: format))
        let token: Token
        if let live = tokens[keyed], live.anchor.matches(anchor) {
            token = live
        } else {
            mintedTokens += 1
            token = Token(id: Self.tokenPrefix + String(mintedTokens), keyed: keyed, anchor: anchor, format: format,
                          slot: slot, order: mintedTokens, out: out)
            tokens[keyed] = token
            tokensById[token.id] = token
        }
        token.out = out
        token.drawnBytes = drawnBytes
        token.seen = captures + walks
        if token.state == .pending, token.job == nil {
            token.minting = true
            submit(token, lazyImage: lazyImage, bitmap)
            token.minting = false
        }
        if lazyImage, !inScreenshotWalk {
            if token.state == .pending, token.job == nil, let shown = shownLast[slot], shown !== token,
               shown.state == .ready, tokensById[shown.id] === shown {
                shown.seen = captures + walks
                shownNow[slot] = shown
                return shown.id
            }
            shownNow[slot] = token
        }
        return token.settledInline ? token.direct : token.id
    }

    var isScreenshotWalk: Bool { inScreenshotWalk }

    func hasToken(_ id: String) -> Bool { tokensById[id].map { $0.state != .final } ?? false }

    var liveTokenCount: Int { tokensById.values.filter { $0.state != .final }.count }

    @_spi(Engine) public func isPending(token id: String) -> Bool { tokensById[id]?.state == .pending }

    package func release(token id: String) -> (id: String, format: Format)? {
        guard let token = tokensById[id], token.state == .ready, let imageId = token.imageId else { return nil }
        if let bytes = token.bytes {
            if !known.contains(imageId) { send(imageId, token.format, bytes, token.out) }
            token.bytes = nil
        }
        return (imageId, token.format)
    }

    package func ready(token id: String) -> (id: String, format: Format, bytes: Data?, out: ResourceSink)? {
        guard let token = tokensById[id], token.state == .ready, let imageId = token.imageId else { return nil }
        return (imageId, token.format, known.contains(imageId) ? nil : token.bytes, token.out)
    }

    package func skip(token id: String) {
        guard let token = tokensById[id], token.state == .pending, let job = token.job, job.trySkip() else { return }
        token.job = nil
        queue.removeAll { $0 === job }
        token.answer(false)
    }

    private func submit(_ token: Token, lazyImage: Bool, _ bitmap: @escaping @Sendable () -> CGImage?) {
        let (keyed, slot) = (token.keyed, token.slot)
        if let failed = backoff[keyed], failed.anchor.matches(token.anchor), clock() < failed.until { return }
        if inScreenshotWalk {
            guard queue.count < maxQueued else { return }
        } else {
            if lazyImage, defersLazyImages {
                seenNow[keyed] = token.anchor
                let deferred = deferredLast[slot] ?? 0
                if seenLast[keyed]?.matches(token.anchor) != true, deferred < 2 {
                    deferredNow[slot] = deferred + 1
                    return
                }
            }
            if queue.count >= maxQueued || !priority.isEmpty && !priority.contains(slot) {
                denied.insert(slot)
                return
            }
            priority.remove(slot)
        }
        enqueue(token, bitmap)
    }

    private func enqueue(_ token: Token, _ bitmap: @escaping @Sendable () -> CGImage?) {
        let job = Job(epoch: epoch)
        job.token = token
        job.load(bitmap)
        token.job = job
        queue.append(job)
        let (main, known, listed, format, maxBytes) = (self.main, self.known, self.listed, token.format, limit.bytes)
        worker { [self] in
            let outcome: Outcome = job.claim().map { Self.encode($0, format, known, listed, maxBytes) } ?? .skipped
            main { MainActor.assumeIsolated { self.land(job, outcome) } }
        }
        enforceCap()
    }

    fileprivate func landToken(_ token: Token, _ job: Job, _ outcome: Outcome) {
        guard token.job === job else { return }
        token.job = nil
        guard token.state == .pending else { return }
        switch outcome {
        case .skipped: return
        case .failed:
            if !token.foreign { fail(token.keyed, token.anchor) }
            settleInline(token, nil)
            finish(token)
            pool?.resolved(token.id)
        case .encoded(let id, let bytes):
            backoff[token.keyed] = nil
            if token.minting {
                if let bytes { send(id, token.format, bytes, token.out) }
                settleInline(token, id)
                (token.state, token.imageId) = (.ready, id)
                return
            }
            (token.state, token.imageId, token.bytes) = (.ready, id, bytes)
            token.answer(true)
            pool?.resolved(token.id)
            if !token.foreign, isUnclaimed(token) { onKept?() }
        }
    }

    private func settleInline(_ token: Token, _ id: String?) {
        guard token.minting else { return }
        (token.settledInline, token.direct) = (true, id)
    }

    fileprivate func finish(_ token: Token) {
        token.state = .final
        token.bytes = nil
        if tokens[token.keyed] === token { tokens[token.keyed] = nil }
        if !token.foreign { tokensById[token.id] = nil }
        token.answer(false)
    }

    private func isUnclaimed(_ token: Token) -> Bool {
        token.state == .ready && token.bytes != nil && pool?.holds(token.id) != true
    }

    package func trim() {
        for token in tokensById.values where isUnclaimed(token) { finish(token) }
    }

    private var pendingBytes: Int {
        tokensById.values.reduce(0) { $0 + ($1.state == .pending && $1.job != nil ? $1.drawnBytes : 0) }
    }

    private func enforceCap() {
        func total() -> Int {
            tokensById.values.reduce(0) { sum, token in
                switch token.state {
                case .pending: sum + (token.job == nil ? 0 : token.drawnBytes)
                case .ready: sum + (isUnclaimed(token) ? token.bytes?.count ?? 0 : 0)
                case .final: sum
                }
            }
        }
        guard total() > maxPendingBytes else { return }
        for token in tokensById.values.filter(isUnclaimed).sorted(by: { $0.order < $1.order }) {
            finish(token)
            if total() <= maxPendingBytes { return }
        }
        let drawn = tokensById.values.filter { $0.state == .pending && $0.job != nil && $0.drawnBytes > 0 }
        for token in drawn.sorted(by: { $0.order < $1.order }) {
            finish(token)
            pool?.resolved(token.id)
            if total() <= maxPendingBytes { break }
        }
    }

    package func foreign(_ id: String, out: ResourceSink) {
        guard tokensById[id] == nil else { return }
        tokensById[id] = flutterToken(id, out)
    }

    private func flutterToken(_ id: String, _ out: ResourceSink) -> Token {
        mintedTokens += 1
        return Token(id: id, keyed: AnyHashable(id), anchor: Anchor(nil), format: .png, slot: -1, order: mintedTokens,
                     out: out, foreign: true)
    }

    package func emit(token id: String, rgba: Data, width: Int, height: Int, format: Format, out: ResourceSink,
              reply: @escaping (Bool) -> Void) {
        var live = tokensById[id]
        if live?.state == .ready { return reply(true) }
        if live == nil || live?.state == .final {
            live = flutterToken(id, out)
            tokensById[id] = live
        }
        guard let token = live else { return }
        if token.job != nil { return token.replies.append(reply) }
        guard pendingBytes < maxPendingBytes else { return reply(false) }
        token.replies.append(reply)
        (token.format, token.out, token.drawnBytes, token.seen) = (format, out, rgba.count, 0)
        enqueue(token) { Self.straightImage(rgba, width, height) }
    }

    nonisolated private static func straightImage(_ rgba: Data, _ width: Int, _ height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: rgba as CFData)
        else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
