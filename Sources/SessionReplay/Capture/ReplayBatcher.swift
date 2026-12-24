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
import UIKit
import ImageIO
import Compression
import Network
import CryptoKit
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

struct ReplaySession: Equatable, Sendable {
    let id: String
    let creationTime: Int
}

struct ResourceBytes: Equatable, Sendable {
    let hash: String
    let mimeType: String
    let bytes: Data
}

protocol ReplayTransport: ResourceSink, AnyObject {
    var forgetResource: (@MainActor (String) -> Void)? { get set }
    func write(_ envelope: ReplayEnvelope)
    func write(_ envelope: SlotEnvelope)
    func flush()
    func flush(then done: @escaping @Sendable () -> Void)
    func close()
    func uploaded(_ hash: String) -> Bool
    func onHealth(_ report: @escaping @Sendable ([String: Int]) -> Void)
    func droppedUnattributed()
    func onSent(_ listener: @escaping @Sendable (ReplaySession, Bool) -> Void)
}

extension ReplayTransport {
    func uploaded(_ hash: String) -> Bool { false }
    func onHealth(_ report: @escaping @Sendable ([String: Int]) -> Void) {}
    func droppedUnattributed() {}
    func onSent(_ listener: @escaping @Sendable (ReplaySession, Bool) -> Void) {}
}

protocol ReplaySender: AnyObject {
    func async(_ work: @escaping @Sendable () -> Void)
    func asyncAfter(ms: Int, _ work: @escaping @Sendable () -> Void)
    func shutdown()
    var isShutdown: Bool { get }
}

final class DispatchReplaySender: ReplaySender, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.coralogix.sessionreplay.batcher", qos: .utility)
    private let lock = NSLock()
    private var down = false

    init() {}

    var isShutdown: Bool { lock.withLock { down } }
    func shutdown() { lock.withLock { down = true } }

    func async(_ work: @escaping @Sendable () -> Void) {
        guard !isShutdown else { return }
        queue.async(execute: work)
    }

    func asyncAfter(ms: Int, _ work: @escaping @Sendable () -> Void) {
        guard !isShutdown else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(ms), execute: work)
    }
}

final class ReplayNetwork: @unchecked Sendable {
    static let shared = ReplayNetwork()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var up: Bool?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            lock.withLock { up = path.status != .unsatisfied }
        }
        monitor.start(queue: DispatchQueue(label: "com.coralogix.sessionreplay.network", qos: .utility))
    }

    var online: Bool { lock.withLock { up ?? true } }
}

final class ReplayBatcher: ReplayTransport, @unchecked Sendable {
    static let maxBatchBytes = 1_572_864
    static let tickMs = 10_000
    static let requestTimeout: TimeInterval = 15
    static let launch = UUID().uuidString
    static let sendOffsetsMs = [0, 30_000, 120_000]
    static let maxFailedUploads = 16
    static let maxRetryAfterMs = 3_600_000
    static let maxAgeMs = 7 * 86_400_000
    static let uploadedTtlMs = 48 * 3_600_000
    static let maxDiskBytes = 50 * 1024 * 1024
    static let maxHandoffBytes = 10 * 1024 * 1024
    static let healthPeriodMs = 300_000

    private let target: @Sendable () -> UploadTarget?
    private let session: @Sendable () -> ReplaySession
    private let directory: URL
    private let uploadedFile: URL
    private let launch: String
    private let online: @Sendable () -> Bool
    private let sender: ReplaySender
    private let clock: @Sendable () -> Int
    private let main: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let onFatal: @Sendable () -> Void
    private let client: URLSession

    private let forgetLock = NSLock()
    private var _forgetResource: (@MainActor (String) -> Void)?
    var forgetResource: (@MainActor (String) -> Void)? {
        get { forgetLock.withLock { _forgetResource } }
        set { forgetLock.withLock { _forgetResource = newValue } }
    }

    private let healthLock = NSLock()
    private var health: (@Sendable ([String: Int]) -> Void)?
    private var sentListener: (@Sendable (ReplaySession, Bool) -> Void)?

    private let handoffLock = NSLock()
    private var handoff: [Item] = []
    private var handoffImageBytes = 0
    private var handoffCapped: [ResourceBytes] = []

    private let uploadedLock = NSLock()
    private var uploadedAt: [String: Int] = [:]

    private var recordBuffers: [Buffer] = []
    private var slotBuffers: [Buffer] = []
    private var imageBuffers: [Buffer] = []
    private var batches: [Batch] = []
    private var leftovers: [Batch] = []
    private var parked: [Batch] = []
    private var queuedHashes = Set<String>()
    private var droppedHashes = Set<String>()
    private var uploadedBytes = 0
    private var steps: [Step] = []
    private var draining = false
    private var waiters: [Waiter] = []
    private var counts = Dictionary(uniqueKeysWithValues: Count.all.map { ($0, 0) })
    private lazy var lastHealth = state(zero: true)

    init(target: @escaping @Sendable () -> UploadTarget?, session: @escaping @Sendable () -> ReplaySession,
         directory: URL,
         launch: String = ReplayBatcher.launch,
         online: @escaping @Sendable () -> Bool = { ReplayNetwork.shared.online },
         sender: ReplaySender = DispatchReplaySender(),
         clock: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
         main: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         onFatal: @escaping @Sendable () -> Void = {},
         client: URLSession = ReplayBatcher.noRedirectClient(configuration: .ephemeral)) {
        self.target = target
        self.session = session
        self.directory = directory
        uploadedFile = directory.appendingPathComponent("uploaded")
        self.launch = launch
        self.online = online
        self.sender = sender
        self.clock = clock
        self.main = main
        self.onFatal = onFatal
        self.client = client
        sender.async { [self] in scan() }
        sender.asyncAfter(ms: Self.tickMs) { [self] in tick() }
        sender.asyncAfter(ms: Self.healthPeriodMs) { [self] in healthTick() }
    }

    func write(_ envelope: ReplayEnvelope) { offer(.record(envelope)) }

    func write(_ envelope: SlotEnvelope) { offer(.slot(envelope)) }

    func write(hash: String, mimeType: String, bytes: Data) {
        offer(.image(ResourceBytes(hash: hash, mimeType: mimeType, bytes: bytes), session()))
    }

    func flush() {
        sender.async { [self] in
            flushAll()
            report()
        }
    }

    func flush(then done: @escaping @Sendable () -> Void) {
        sender.async { [self] in
            flushAll(then: { [self] in
                waiters.append(Waiter(tickets: Set(batches.filter(\.inRound).map(ObjectIdentifier.init)), done: done))
                checkWaiters()
            })
            report()
        }
    }

    func close() {
        flush(then: { [self] in sender.shutdown() })
    }

    func uploaded(_ hash: String) -> Bool {
        guard let t = target() else { return false }
        let key = "\(Self.destination(t)) \(hash)"
        return uploadedLock.withLock { uploadedAt[key] }.map { clock() - $0 < Self.uploadedTtlMs } ?? false
    }

    private static func destination(_ t: UploadTarget) -> String {
        Insecure.MD5.hash(data: Data("\(t.url.absoluteString)\n\(t.publicKey)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func onHealth(_ report: @escaping @Sendable ([String: Int]) -> Void) { healthLock.withLock { health = report } }

    func onSent(_ listener: @escaping @Sendable (ReplaySession, Bool) -> Void) { healthLock.withLock { sentListener = listener } }

    func droppedUnattributed() { sender.async { [self] in tally(Count.unattributed) } }

    private enum Item {
        case record(ReplayEnvelope)
        case slot(SlotEnvelope)
        case image(ResourceBytes, ReplaySession)
    }

    private func offer(_ item: Item) {
        guard !sender.isShutdown else { return }
        handoffLock.withLock {
            handoff.append(item)
            guard case .image(let r, _) = item else { return }
            handoffImageBytes += r.bytes.count
            while handoffImageBytes > Self.maxHandoffBytes,
                  let i = handoff.firstIndex(where: { if case .image = $0 { true } else { false } }),
                  case .image(let gone, _) = handoff.remove(at: i) {
                handoffImageBytes -= gone.bytes.count
                handoffCapped.append(gone)
            }
        }
        sender.async { [self] in take() }
    }

    var pendingHandoffBytes: Int { handoffLock.withLock { handoffImageBytes } }

    private func take() {
        let (items, capped) = handoffLock.withLock { () -> ([Item], [ResourceBytes]) in
            defer { (handoff, handoffImageBytes, handoffCapped) = ([], 0, []) }
            return (handoff, handoffCapped)
        }
        for r in capped {
            tally(Count.cap)
            if !queuedHashes.contains(r.hash) { forget([r.hash]) }
        }
        let json = JSONEncoder()
        var sized: [(item: Item, data: Data)] = items.map { item in
            switch item {
            case .record(let e): (item, (try? json.encode(e)) ?? Data())
            case .slot(let e): (item, (try? json.encode(e)) ?? Data())
            case .image(let r, _): (item, r.bytes)
            }
        }
        var total = sized.reduce(0) { $0 + $1.data.count }
        while total > Self.maxHandoffBytes,
              let i = sized.firstIndex(where: { if case .image = $0.item { true } else { false } }) ?? sized.indices.first {
            let gone = sized.remove(at: i)
            total -= gone.data.count
            tally(Count.cap)
            if case .image(let r, _) = gone.item, !queuedHashes.contains(r.hash) { forget([r.hash]) }
        }
        for (item, data) in sized {
            switch item {
            case .record(let e): add(e, data)
            case .slot(let e): add(e, data)
            case .image(let r, let pair): addImage(r, pair)
            }
        }
    }

    private final class Buffer: @unchecked Sendable {
        let key: [String]
        let batch: Batch
        var records: [ReplayEnvelope] = []
        var slots: [SlotEnvelope] = []
        var images: [ResourceBytes] = []
        var bytes = 0
        init(key: [String], batch: Batch) { self.key = key; self.batch = batch }
    }

    private final class Batch: @unchecked Sendable {
        let file: URL
        let type: String
        let session: ReplaySession
        let slotId: String?
        let writtenAt: Int
        let launch: String
        var bytes = 0
        var failures = 0
        var segment = 0
        var hashes: [String] = []
        var open = true
        var dead = false
        var inRound = false
        var stopped = false
        var roundStart = 0
        var slot = 0
        var prepared = true
        var diskFailed = false
        var json: Data?
        var memImages: [ResourceBytes]?
        var screenshot = false
        init(file: URL, type: String, session: ReplaySession, slotId: String?, writtenAt: Int, launch: String) {
            (self.file, self.type, self.session, self.slotId, self.writtenAt, self.launch) = (file, type, session, slotId, writtenAt, launch)
        }
    }

    private func open(_ type: String, _ pair: ReplaySession, _ slotId: String? = nil, screenshot: Bool = false) -> Batch {
        let at = clock()
        let b = Batch(file: directory.appendingPathComponent("\(at)-\(UUID().uuidString).batch"), type: type, session: pair,
                      slotId: slotId, writtenAt: at, launch: launch)
        b.screenshot = screenshot
        batches.append(b)
        return b
    }

    private func buffer(_ list: inout [Buffer], _ key: [String], _ make: () -> Batch) -> Buffer {
        if let found = list.first(where: { $0.key == key }) { return found }
        let made = Buffer(key: key, batch: make())
        list.append(made)
        return made
    }

    private func add(_ envelope: ReplayEnvelope, _ data: Data) {
        let pair = ReplaySession(id: envelope.sessionId, creationTime: envelope.sessionCreationTime)
        let key = [envelope.sessionId, String(envelope.sessionCreationTime), envelope.os, envelope.framework,
                   envelope.subFramework ?? "\u{0}", envelope.screenshotId ?? "\u{0}"]
        if let b = recordBuffers.first(where: { $0.key == key }), b.bytes + data.count > Self.maxBatchBytes { sendEarly(b) }
        let target = buffer(&recordBuffers, key) { open(Kind.records, pair, screenshot: envelope.screenshotId != nil) }
        store(target.batch, [(Frame.item, data)])
        target.records.append(envelope)
        target.bytes += data.count
        if target.bytes >= Self.maxBatchBytes { sendEarly(target) }
    }

    private func add(_ envelope: SlotEnvelope, _ data: Data) {
        let pair = ReplaySession(id: envelope.sessionId, creationTime: envelope.sessionCreationTime)
        let key = [envelope.sessionId, String(envelope.sessionCreationTime), envelope.slotId, envelope.format,
                   envelope.screenshotId ?? "\u{0}"]
        if let b = slotBuffers.first(where: { $0.key == key }), b.bytes + data.count > Self.maxBatchBytes { sendEarly(b) }
        let target = buffer(&slotBuffers, key) { open(Kind.slots, pair, envelope.slotId, screenshot: envelope.screenshotId != nil) }
        store(target.batch, [(Frame.item, data)])
        target.slots.append(envelope)
        target.bytes += data.count
        if target.bytes >= Self.maxBatchBytes { sendEarly(target) }
    }

    private func addImage(_ input: ResourceBytes, _ pair: ReplaySession) {
        guard !uploaded(input.hash), queuedHashes.insert(input.hash).inserted else { return }
        let image = input
        let key = [pair.id, String(pair.creationTime)]
        let meta = (try? JSONSerialization.data(withJSONObject: ["hash": image.hash, "mimeType": image.mimeType])) ?? Data()
        if let b = imageBuffers.first(where: { $0.key == key }), b.bytes + image.bytes.count > Self.maxBatchBytes { sendEarly(b) }
        let target = buffer(&imageBuffers, key) { open(Kind.images, pair) }
        store(target.batch, [(Frame.meta, meta), (Frame.bytes, image.bytes)])
        target.images.append(image)
        target.batch.hashes.append(image.hash)
        target.bytes += image.bytes.count
        if target.bytes >= Self.maxBatchBytes { sendEarly(target) }
    }

    private func store(_ b: Batch, _ frames: [(UInt8, Data)]) {
        let all = b.bytes == 0 ? [(Frame.header, header(b))] + frames : frames
        let data = Self.framed(all)
        makeRoom(data.count, keeping: b)
        if !Self.append(b.file, data) { b.diskFailed = true }
        b.bytes += data.count
    }

    private func makeRoom(_ n: Int, keeping b: Batch) {
        while batches.reduce(0, { $0 + $1.bytes }) + uploadedBytes + n > Self.maxDiskBytes,
              let victim = batches.first(where: { $0 !== b && $0.type == Kind.images }) ?? batches.first(where: { $0 !== b }) {
            drop(victim, Count.cap)
        }
    }

    private func detach(_ b: Batch) {
        recordBuffers.removeAll { $0.batch === b }
        slotBuffers.removeAll { $0.batch === b }
        imageBuffers.removeAll { $0.batch === b }
    }

    private func sendEarly(_ b: Buffer) {
        detach(b.batch)
        switch b.batch.type {
        case Kind.records: send([b], [], flushImages: false)
        case Kind.slots: send([], [b], flushImages: false)
        default: step { [self] in sendImages(b) }
        }
    }

    private func tick() {
        sender.asyncAfter(ms: Self.tickMs) { [self] in tick() }
        flushAll()
    }

    private func healthTick() {
        sender.asyncAfter(ms: Self.healthPeriodMs) { [self] in healthTick() }
        report()
    }

    private func flushAll(then: (@Sendable () -> Void)? = nil) {
        startLeftovers()
        let p = parked
        parked = []
        for b in p where !b.dead {
            b.inRound = true
            attempt(b)
        }
        let (r, s) = (recordBuffers, slotBuffers)
        (recordBuffers, slotBuffers) = ([], [])
        send(r, s, flushImages: true, then: then)
    }

    private final class Step: @unchecked Sendable {
        var run: (() -> Void)?
        init(_ run: (() -> Void)?) { self.run = run }
    }

    @discardableResult
    private func step(_ run: (() -> Void)?) -> Step {
        let s = Step(run)
        steps.append(s)
        runSteps()
        return s
    }

    private func runSteps() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while let run = steps.first?.run {
            steps.removeFirst()
            run()
        }
    }

    private func send(_ r: [Buffer], _ s: [Buffer], flushImages: Bool, then: (@Sendable () -> Void)? = nil) {
        (r + s).forEach { $0.batch.open = false }
        let records = r.map { ($0.batch, Self.merged($0.records)) }, slots = s.map { ($0.batch, Self.merged($0.slots)) }
        step { [self] in
            let json = JSONEncoder()
            for (b, e) in records { seal(b, (try? json.encode(e)) ?? Data(), Self.segment(e)) }
            for (b, e) in slots { seal(b, (try? json.encode(e)) ?? Data(), Self.segment(e)) }
            if flushImages {
                let images = imageBuffers
                imageBuffers = []
                images.forEach(sendImages)
            }
            then?()
        }
    }

    private func seal(_ b: Batch, _ json: Data, _ segment: Int?) {
        guard !b.dead else { return }
        b.segment = segment ?? clock()
        keep(b, json)
        startRound(b)
    }

    private func sendImages(_ buffer: Buffer) {
        let b = buffer.batch
        b.open = false
        guard !b.dead else { return }
        if b.diskFailed { b.memImages = buffer.images }
        b.segment = clock()
        startRound(b)
    }

    private func startLeftovers() {
        let l = leftovers
        leftovers = []
        l.forEach(startRound)
    }

    private func startRound(_ b: Batch) {
        startLeftovers()
        guard !b.dead else { return }
        (b.inRound, b.roundStart, b.slot) = (true, clock(), 0)
        attempt(b)
    }

    private func attempt(_ b: Batch) {
        guard !b.dead else { return }
        if clock() - b.writtenAt > Self.maxAgeMs { return drop(b, Count.age) }
        guard online() else {
            parked.append(b)
            return endRound(b)
        }
        if !b.prepared {
            guard let raw = Self.read(b.file)?.frames else { return next(b, hold: 0, failed: false) }
            b.prepared = true
            guard prepare(b, raw) else { return drop(b, nil) }
        }
        let file = b.json == nil && b.memImages == nil ? Self.read(b.file)?.frames : []
        guard let frames = file else { return next(b, hold: 0, failed: false) }
        guard let target = target() else {
            parked.append(b)
            return endRound(b)
        }
        guard let (body, boundary) = request(b, frames, target) else { return drop(b, nil) }
        let (status, retryAfter) = post(body, boundary, target)
        if let status, (200..<300).contains(status) { return sent(b, body.count, target) }
        if let status, (400..<500).contains(status), status != 408, status != 429 {
            drop(b, Count.fourxx)
            return stop(b)
        }
        tally(Count.failed)
        b.failures += 1
        let mark = Self.framed([(Frame.failure, Data())])
        makeRoom(mark.count, keeping: b)
        Self.append(b.file, mark)
        b.bytes += mark.count
        if b.failures >= Self.maxFailedUploads { return drop(b, Count.budget) }
        next(b, hold: hold(retryAfter), failed: true)
    }

    private func next(_ b: Batch, hold: Int, failed: Bool) {
        b.slot += 1
        let now = clock()
        let last = b.roundStart + Self.sendOffsetsMs[Self.sendOffsetsMs.count - 1]
        guard b.slot < Self.sendOffsetsMs.count, hold == 0 || now + hold <= last, !sender.isShutdown else {
            if failed { stop(b) }
            return endRound(b)
        }
        let due = max(b.roundStart + Self.sendOffsetsMs[b.slot], now + hold)
        sender.asyncAfter(ms: due - now) { [self] in attempt(b) }
    }

    private func stop(_ b: Batch) {
        guard b.type != Kind.images, b.launch == launch, !b.stopped else { return }
        b.stopped = true
        onFatal()
    }

    private func endRound(_ b: Batch) {
        b.inRound = false
        let id = ObjectIdentifier(b)
        waiters.forEach { $0.tickets.remove(id) }
        checkWaiters()
    }

    private func sent(_ b: Batch, _ bodyBytes: Int, _ target: UploadTarget) {
        remove(b)
        tally(Count.sent)
        tally(Count.bytes, bodyBytes)
        if b.type == Kind.images {
            let at = clock()
            let d = Self.destination(target)
            uploadedLock.withLock { b.hashes.forEach { uploadedAt["\(d) \($0)"] = at } }
            for h in b.hashes {
                queuedHashes.remove(h)
                if droppedHashes.remove(h) != nil { tally(Count.resent) }
            }
            let lines = Data(b.hashes.map { "\(d) \($0) \(at)\n" }.joined().utf8)
            Self.append(uploadedFile, lines)
            uploadedBytes += lines.count
        }
        healthLock.withLock { sentListener }?(b.session, b.type != Kind.images && !b.screenshot)
        endRound(b)
    }

    private func drop(_ b: Batch, _ reason: String?) {
        remove(b)
        if let reason { tally(reason) }
        if b.type == Kind.images { forget(b.hashes) }
        if b.open { detach(b) }
        endRound(b)
    }

    private func remove(_ b: Batch) {
        b.dead = true
        batches.removeAll { $0 === b }
        try? FileManager.default.removeItem(at: b.file)
    }

    private func forget(_ hashes: [String]) {
        guard !hashes.isEmpty else { return }
        hashes.forEach { queuedHashes.remove($0); droppedHashes.insert($0) }
        main { [self] in MainActor.assumeIsolated { if let forget = forgetResource { hashes.forEach(forget) } } }
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()

    private func hold(_ value: String?) -> Int {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return 0 }
        if let s = Int(v) ?? (v.allSatisfy(\.isWholeNumber) ? Int.max : nil) {
            return min(max(s, 0), Self.maxRetryAfterMs / 1000) * 1000
        }
        let ms = Self.httpDate.date(from: v).map { Int($0.timeIntervalSince1970 * 1000) - clock() } ?? 0
        return min(max(ms, 0), Self.maxRetryAfterMs)
    }

    private final class Waiter {
        var tickets: Set<ObjectIdentifier>
        let done: @Sendable () -> Void
        init(tickets: Set<ObjectIdentifier>, done: @escaping @Sendable () -> Void) { self.tickets = tickets; self.done = done }
    }

    private func checkWaiters() {
        let ready = waiters.filter { $0.tickets.isEmpty }
        waiters.removeAll { $0.tickets.isEmpty }
        ready.forEach { $0.done() }
    }

    private func request(_ b: Batch, _ frames: [(kind: UInt8, data: Data)], _ target: UploadTarget) -> (Data, String)? {
        let resources: [[String: String]], chunks: [Data]
        if let json = b.json {
            (resources, chunks) = ([], [json])
        } else if let mem = b.memImages {
            (resources, chunks) = (mem.map { ["hash": $0.hash, "mimeType": $0.mimeType] }, mem.map(\.bytes))
        } else if b.type == Kind.images {
            let p = Self.pairs(frames)
            (resources, chunks) = (p.map(\.meta), p.map(\.bytes))
        } else {
            (resources, chunks) = ([], frames.filter { $0.kind == Frame.item }.map(\.data))
        }
        guard !chunks.isEmpty else { return nil }
        var meta: [String: Any] = ["type": b.type, "applicationName": target.applicationName, "sessionId": b.session.id,
                                   "sessionCreationTime": b.session.creationTime, "segmentTimestamp": b.segment]
        if let slotId = b.slotId { meta["slotId"] = slotId }
        if b.type == Kind.images { meta["resources"] = resources }
        let boundary = "cxsr-" + UUID().uuidString
        var body = Data()
        func part(_ head: String, _ data: Data) {
            body.append(Data("--\(boundary)\r\n\(head)\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        part("Content-Disposition: form-data; name=\"metaData\"\r\nContent-Type: application/json",
             (try? JSONSerialization.data(withJSONObject: meta)) ?? Data())
        for (n, chunk) in chunks.enumerated() {
            part("Content-Disposition: form-data; name=\"chunk\"; filename=\"chunk\(n).gz\"\r\nContent-Type: application/gzip",
                 Self.gzip(chunk))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return (body, boundary)
    }

    static func noRedirectClient(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration, delegate: NoRedirect.shared, delegateQueue: nil)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = NoRedirect()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var closed = false
        private var value: (status: Int?, retryAfter: String?) = (nil, nil)
        func set(_ status: Int?, _ retryAfter: String?) { lock.withLock { if !closed { value = (status, retryAfter) } } }
        func close() -> (status: Int?, retryAfter: String?) { lock.withLock { closed = true; return value } }
    }

    private func post(_ body: Data, _ boundary: String, _ target: UploadTarget) -> (status: Int?, retryAfter: String?) {
        var request = URLRequest(url: target.url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(target.publicKey)", forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "X-Coralogix-Internal")
        request.httpBody = body
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        let task = client.dataTask(with: request) { _, response, error in
            if error == nil, let http = response as? HTTPURLResponse {
                answer.set(http.statusCode, http.value(forHTTPHeaderField: "Retry-After"))
            }
            done.signal()
        }
        if #available(iOS 15, *) { task.delegate = NoRedirect.shared }
        task.resume()
        if done.wait(timeout: .now() + Self.requestTimeout) == .timedOut { task.cancel() }
        return answer.close()
    }

    private func scan() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dir = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        loadUploaded()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        files.filter { $0.pathExtension == "tmp" }.forEach { try? FileManager.default.removeItem(at: $0) }
        let found = files.filter { $0.pathExtension == "batch" }.compactMap { file -> Batch? in
            guard let read = Self.read(file, payloads: false) else { return nil }
            if let b = load(file, read) { return b }
            try? FileManager.default.removeItem(at: file)
            return nil
        }.filter { $0.launch != launch }
            .sorted { $0.writtenAt < $1.writtenAt }
        var ready: [Batch] = []
        for b in found {
            batches.append(b)
            if clock() - b.writtenAt > Self.maxAgeMs {
                drop(b, Count.age)
            } else if b.type != Kind.images {
                b.prepared = false
                ready.append(b)
            } else if b.hashes.isEmpty {
                drop(b, nil)
            } else {
                queuedHashes.formUnion(b.hashes)
                b.segment = b.writtenAt
                ready.append(b)
            }
        }
        leftovers = [Kind.records, Kind.slots, Kind.images].flatMap { t in ready.filter { $0.type == t } }
    }

    private func load(_ file: URL, _ read: (frames: [(kind: UInt8, data: Data)], size: Int)) -> Batch? {
        let (frames, size) = read
        guard let h = frames.first, h.kind == Frame.header,
              let j = try? JSONSerialization.jsonObject(with: h.data) as? [String: Any],
              let type = j["type"] as? String, let launch = j["launch"] as? String, let written = j["written"] as? Int,
              let sid = j["sid"] as? String, let created = j["created"] as? Int else { return nil }
        let b = Batch(file: file, type: type, session: ReplaySession(id: sid, creationTime: created), slotId: j["slot"] as? String,
                      writtenAt: written, launch: launch)
        b.open = false
        b.screenshot = j["shot"] as? Bool ?? false
        b.bytes = size
        b.failures = frames.filter { $0.kind == Frame.failure }.count
        b.hashes = Self.pairs(frames).compactMap { $0.meta["hash"] }
        return b
    }

    private func prepare(_ b: Batch, _ frames: [(kind: UInt8, data: Data)]) -> Bool {
        let items = frames.filter { $0.kind == Frame.item }.map(\.data)
        let decoder = JSONDecoder(), json = JSONEncoder()
        switch b.type {
        case Kind.records:
            let all = items.compactMap { try? decoder.decode(ReplayEnvelope.self, from: $0) }
            guard !all.isEmpty, all.count == items.count else { return false }
            var e = Self.merged(all)
            e.sessionCreationTime = b.session.creationTime
            e = Self.notAvailable(e)
            b.segment = Self.segment(e) ?? b.writtenAt
            keep(b, (try? json.encode(e)) ?? Data())
        case Kind.slots:
            let all = items.compactMap { try? decoder.decode(SlotEnvelope.self, from: $0) }
            guard !all.isEmpty, all.count == items.count else { return false }
            var e = Self.merged(all)
            e.sessionCreationTime = b.session.creationTime
            e = Self.notAvailable(e)
            b.segment = Self.segment(e) ?? b.writtenAt
            keep(b, (try? json.encode(e)) ?? Data())
        default:
            return false
        }
        return true
    }

    private func loadUploaded() {
        guard let data = try? Data(contentsOf: uploadedFile) else { return }
        let now = clock()
        var live: [String: Int] = [:]
        var stale = false
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 3, let at = Int(parts[2]), now - at < Self.uploadedTtlMs else { stale = true; continue }
            if live.updateValue(at, forKey: "\(parts[0]) \(parts[1])") != nil { stale = true }
        }
        uploadedLock.withLock { uploadedAt = live }
        uploadedBytes = data.count
        guard stale else { return }
        let pruned = Data(live.map { "\($0.key) \($0.value)\n" }.joined().utf8)
        _ = Self.replace(uploadedFile, pruned)
        uploadedBytes = pruned.count
    }

    private enum Count {
        static let sent = "batchesSent", bytes = "bytesSent", failed = "failedAttempts", fourxx = "dropped4xx"
        static let budget = "droppedBudget", age = "droppedAge", cap = "droppedCap", resent = "imagesResent"
        static let all = [sent, bytes, failed, fourxx, budget, age, cap, resent]
        static let unattributed = "droppedUnattributed"
    }

    private func tally(_ key: String, _ n: Int = 1) { counts[key, default: 0] += n }

    private func state(zero: Bool = false) -> [String: Int] {
        var s = zero ? counts.mapValues { _ in 0 } : counts
        s["queueBatches"] = zero ? 0 : batches.count
        s["queueBytes"] = zero ? 0 : batches.reduce(0) { $0 + $1.bytes }
        s["oldestAgeMillis"] = zero ? 0 : batches.map(\.writtenAt).min().map { clock() - $0 } ?? 0
        return s
    }

    private func report() {
        let s = state()
        guard s != lastHealth else { return }
        lastHealth = s
        healthLock.withLock { health }?(s)
    }

    private enum Kind {
        static let records = "records", slots = "slot-records", images = "resource"
    }

    private enum Frame {
        static let header: UInt8 = 1, item: UInt8 = 2, meta: UInt8 = 3, bytes: UInt8 = 4, failure: UInt8 = 5
    }

    private func header(_ b: Batch) -> Data {
        var h: [String: Any] = ["type": b.type, "launch": b.launch, "written": b.writtenAt, "sid": b.session.id,
                                "created": b.session.creationTime]
        if let slotId = b.slotId { h["slot"] = slotId }
        if b.screenshot { h["shot"] = true }
        return (try? JSONSerialization.data(withJSONObject: h)) ?? Data()
    }

    private func keep(_ b: Batch, _ json: Data) {
        let data = Self.framed([(Frame.header, header(b)), (Frame.item, json)]
            + Array(repeating: (Frame.failure, Data()), count: b.failures))
        if !Self.replace(b.file, data) { (b.diskFailed, b.json) = (true, json) }
        b.bytes = data.count
    }

    private static func replace(_ file: URL, _ data: Data) -> Bool {
        let tmp = URL(fileURLWithPath: file.path + ".tmp")
        guard (try? data.write(to: tmp)) != nil, Darwin.rename(tmp.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return true
    }

    private static func pairs(_ frames: [(kind: UInt8, data: Data)]) -> [(meta: [String: String], bytes: Data)] {
        zip(frames, frames.dropFirst()).compactMap { a, b in
            guard a.kind == Frame.meta, b.kind == Frame.bytes,
                  let m = (try? JSONSerialization.jsonObject(with: a.data)) as? [String: String] else { return nil }
            return (m, b.data)
        }
    }

    private static func framed(_ frames: [(UInt8, Data)]) -> Data {
        var out = Data()
        for (kind, data) in frames {
            out.append(kind)
            withUnsafeBytes(of: UInt32(data.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(data)
        }
        return out
    }

    @discardableResult
    private static func append(_ file: URL, _ data: Data) -> Bool {
        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        return data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
    }

    private static func read(_ file: URL, payloads: Bool = true) -> (frames: [(kind: UInt8, data: Data)], size: Int)? {
        let fd = Darwin.open(file.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        let size = Int(lseek(fd, 0, SEEK_END))
        lseek(fd, 0, SEEK_SET)
        func exactly(_ n: Int) -> Data? {
            var d = Data(count: n)
            var got = 0
            while got < n {
                let r = d.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, n - got) }
                guard r > 0 else { return nil }
                got += r
            }
            return d
        }
        var frames: [(kind: UInt8, data: Data)] = []
        var at = 0
        while at + 5 <= size, let head = exactly(5) {
            let n = Int(head[1]) << 24 | Int(head[2]) << 16 | Int(head[3]) << 8 | Int(head[4])
            guard at + 5 + n <= size else { break }
            if !payloads, head[0] == Frame.item || head[0] == Frame.bytes {
                lseek(fd, off_t(n), SEEK_CUR)
                frames.append((head[0], Data()))
            } else {
                guard let d = exactly(n) else { break }
                frames.append((head[0], d))
            }
            at += 5 + n
        }
        return (frames, size)
    }

    private static func merged(_ group: [ReplayEnvelope]) -> ReplayEnvelope {
        let first = group[0]
        let serials = group.compactMap(\.serials)
        return ReplayEnvelope(sessionId: first.sessionId, framework: first.framework, records: group.flatMap(\.records),
                              subFramework: first.subFramework, screenshotId: first.screenshotId, os: first.os,
                              sessionCreationTime: first.sessionCreationTime,
                              serials: serials.count == group.count ? serials.flatMap { $0 } : nil)
    }

    private static func merged(_ group: [SlotEnvelope]) -> SlotEnvelope {
        let first = group[0]
        return SlotEnvelope(sessionId: first.sessionId, slotId: first.slotId, format: first.format,
                            records: group.flatMap(\.records), screenshotId: first.screenshotId,
                            sessionCreationTime: first.sessionCreationTime)
    }

    private static func segment(_ e: ReplayEnvelope) -> Int? { e.records.map(\.timestamp).max() }

    private static func segment(_ e: SlotEnvelope) -> Int? {
        e.records.compactMap { record -> Int? in
            guard case .object(let o) = record else { return nil }
            switch o["timestamp"] {
            case .int(let t)?: return t
            case .double(let t)?: return Int(t)
            default: return nil
            }
        }.max()
    }

    static func notAvailable(_ envelope: ReplayEnvelope) -> ReplayEnvelope {
        func scrub(_ wireframe: Wireframe) -> Wireframe {
            guard case .image(var image) = wireframe, let id = image.resourceId, ImageEncoder.isToken(id) else { return wireframe }
            (image.resourceId, image.mimeType, image.masked) = (nil, nil, nil)
            return .image(image)
        }
        let records = envelope.records.map { record -> Record in
            switch record {
            case .fullSnapshot(let r):
                return .fullSnapshot(FullSnapshotRecord(timestamp: r.timestamp, width: r.width, height: r.height,
                                                        wireframes: r.wireframes.map(scrub)))
            case .incremental(var r):
                r.adds = r.adds?.map { Add(wireframe: scrub($0.wireframe), previousId: $0.previousId) }
                r.updates = r.updates?.map(scrub)
                return .incremental(r)
            default: return record
            }
        }
        return ReplayEnvelope(sessionId: envelope.sessionId, framework: envelope.framework, records: records,
                              subFramework: envelope.subFramework, screenshotId: envelope.screenshotId, os: envelope.os,
                              sessionCreationTime: envelope.sessionCreationTime, serials: envelope.serials)
    }

    static func notAvailable(_ envelope: SlotEnvelope) -> SlotEnvelope {
        guard envelope.format == "cx-ir" else { return envelope }
        func scrub(_ w: JSONValue) -> JSONValue {
            guard case .object(var o) = w, o["type"] == .string("image"), case .string(let id)? = o["resourceId"],
                  ImageEncoder.isFlutterToken(id) else { return w }
            (o["resourceId"], o["mimeType"], o["masked"]) = (nil, nil, nil)
            return .object(o)
        }
        let records = envelope.records.map { record -> JSONValue in
            guard case .object(var o) = record else { return record }
            for key in ["wireframes", "updates"] { if case .array(let a)? = o[key] { o[key] = .array(a.map(scrub)) } }
            if case .array(let adds)? = o["adds"] {
                o["adds"] = .array(adds.map { add in
                    guard case .object(var a) = add, let w = a["wireframe"] else { return add }
                    a["wireframe"] = scrub(w)
                    return .object(a)
                })
            }
            return .object(o)
        }
        return SlotEnvelope(sessionId: envelope.sessionId, slotId: envelope.slotId, format: envelope.format, records: records,
                            screenshotId: envelope.screenshotId, sessionCreationTime: envelope.sessionCreationTime)
    }

    static func gzip(_ data: Data) -> Data {
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff])
        let capacity = data.count + data.count / 100 + 1024
        var deflated = [UInt8](repeating: 0, count: capacity)
        let n = data.withUnsafeBytes { src -> Int in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(&deflated, capacity, base, data.count, nil, COMPRESSION_ZLIB)
        }
        out.append(contentsOf: n > 0 ? deflated[0..<n] : [0x03, 0x00])
        for v in [crc32(data), UInt32(truncatingIfNeeded: data.count)] {
            out.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24)])
        }
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}
