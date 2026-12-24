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

@MainActor
final class ImagePool: ImageTokenPool {
    private let encoder: ImageEncoder
    nonisolated(unsafe) private let emit: (RecorderEvent, Int?) -> Void
    private let captured: @MainActor (Int, Int) -> Void
    private let deadlineMs: Int
    private let postDelayed: @MainActor (Int, @escaping @MainActor () -> Void) -> Void
    nonisolated private let lock = NSRecursiveLock()
    nonisolated(unsafe) private var queue: [Held] = []
    nonisolated(unsafe) private var whenDrained: [() -> Void] = []
    nonisolated(unsafe) private var closing = false
    nonisolated(unsafe) private var stopped = false
    private var captures = 0
    private lazy var out: ResourceSink = EventSink { [emit] in emit($0, nil) }

    private final class Held: @unchecked Sendable {
        let event: RecorderEvent
        let capture: Int?
        let tokens: Set<String>
        var pending: Set<String>
        var expired = false
        var ready: [String: Ready] = [:]
        init(_ event: RecorderEvent, capture: Int?, tokens: Set<String>, pending: Set<String>) {
            (self.event, self.capture, self.tokens, self.pending) = (event, capture, tokens, pending)
        }
    }

    typealias Ready = (id: String, format: ImageEncoder.Format, bytes: Data?, out: ResourceSink)

    convenience init(encoder: ImageEncoder, emit: @escaping (RecorderEvent) -> Void, deadlineMs: Int = 3000,
                     postDelayed: @escaping @MainActor (Int, @escaping @MainActor () -> Void) -> Void = { ms, work in
                         DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { MainActor.assumeIsolated { work() } }
                     }) {
        self.init(encoder: encoder, emit: { event, _ in emit(event) }, captured: { _, _ in }, deadlineMs: deadlineMs,
                  postDelayed: postDelayed)
    }

    init(encoder: ImageEncoder, emit: @escaping (RecorderEvent, Int?) -> Void,
         captured: @escaping @MainActor (Int, Int) -> Void, deadlineMs: Int = 3000,
         postDelayed: @escaping @MainActor (Int, @escaping @MainActor () -> Void) -> Void = { ms, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { MainActor.assumeIsolated { work() } }
         }) {
        self.encoder = encoder
        self.emit = emit
        self.captured = captured
        self.deadlineMs = deadlineMs
        self.postDelayed = postDelayed
        encoder.pool = self
    }

    func write(_ event: RecorderEvent) {
        let tokens: Set<String>
        var capture: Int?
        switch event {
        case .record(let r): tokens = Self.tokens(in: [r]); capture = number(r.timestamp)
        case .snapshot(_, let rs): tokens = Self.tokens(in: rs)
        case .slotRecord(_, let format, let r, let t):
            tokens = format == "cx-ir" ? Self.flutterTokens(in: [r]) : []; capture = number(t)
        case .snapshotSlot(_, _, let format, let rs): tokens = format == "cx-ir" ? Self.flutterTokens(in: rs) : []
        case .started, .stopped, .resource: return emit(event, nil)
        }
        lock.withLock {
            if !stopped { tokens.filter(ImageEncoder.isFlutterToken).forEach { encoder.foreign($0, out: out) } }
            let held = Held(event, capture: capture, tokens: tokens, pending: stopped ? [] : tokens.filter { encoder.isPending(token: $0) })
            if held.pending.isEmpty { return emit(tokens.isEmpty ? event : Self.resolved(held.event, release: answer), capture) }
            for token in tokens where !held.pending.contains(token) { held.ready[token] = encoder.ready(token: token) }
            queue.append(held)
            postDelayed(deadlineMs) { [self] in deadline(held) }
        }
    }

    private func number(_ timestamp: Int) -> Int {
        defer { captures += 1 }
        captured(captures, timestamp)
        return captures
    }

    func flush(_ work: @escaping () -> Void) {
        let now = lock.withLock { queue.isEmpty ? true : { whenDrained.append(work); return false }() }
        if now { work() }
    }

    func emit(token: String, rgba: Data, width: Int, height: Int, format: ImageEncoder.Format,
              reply: @escaping (Bool) -> Void) {
        encoder.emit(token: token, rgba: rgba, width: width, height: height, format: format, out: out, reply: reply)
    }

    func forget(_ id: String) -> [String] { encoder.forget(id) }

    func close() {
        lock.withLock { closing = true }
        encoder.runCloseHooks()
        stopIfDrained()
    }

    nonisolated func drainNow() {
        let out = lock.withLock { () -> [Held] in defer { queue = [] }; return queue }
        guard !out.isEmpty else { return }
        for held in out {
            let release = { (token: String) -> (id: String, format: ImageEncoder.Format)? in
                guard let r = held.ready[token] else { return nil }
                if let bytes = r.bytes { r.out.write(hash: r.id, mimeType: r.format.mimeType, bytes: bytes) }
                return (r.id, r.format)
            }
            emit(Self.resolved(held.event, release: release), held.capture)
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.afterRelease() } }
    }

    private func isWaitedOn(_ token: String) -> Bool { lock.withLock { queue.contains { $0.pending.contains(token) } } }

    func holds(_ token: String) -> Bool { lock.withLock { queue.contains { $0.tokens.contains(token) } } }

    func resolved(_ token: String) {
        lock.withLock {
            for held in queue where held.pending.remove(token) != nil { held.ready[token] = encoder.ready(token: token) }
            release()
        }
    }

    private func deadline(_ held: Held) {
        lock.withLock {
            guard queue.contains(where: { $0 === held }) else { return }
            held.expired = true
            release()
            for token in held.pending where !isWaitedOn(token) { encoder.skip(token: token) }
        }
    }

    private func release() {
        let out = queue.filter { $0.pending.isEmpty || $0.expired }
        guard !out.isEmpty else { return }
        queue.removeAll { held in out.contains { $0 === held } }
        for held in out { emit(Self.resolved(held.event, release: answer), held.capture) }
        afterRelease()
    }

    private func afterRelease() {
        let work = lock.withLock { () -> [() -> Void] in
            guard queue.isEmpty else { return [] }
            defer { whenDrained = [] }
            return whenDrained
        }
        work.forEach { $0() }
        stopIfDrained()
    }

    private func stopIfDrained() {
        let stop = lock.withLock { () -> Bool in
            guard closing, !stopped, queue.isEmpty else { return false }
            stopped = true
            return true
        }
        if stop { encoder.shutdownNow() }
    }

    private func answer(_ token: String) -> (id: String, format: ImageEncoder.Format)? { encoder.release(token: token) }

    nonisolated private static func resolved(
        _ event: RecorderEvent, release: (String) -> (id: String, format: ImageEncoder.Format)?
    ) -> RecorderEvent {
        switch event {
        case .record(let r): return .record(Self.swapped([r], release)[0])
        case .snapshot(let h, let rs): return .snapshot(handle: h, records: Self.swapped(rs, release))
        case .slotRecord(let s, let f, let r, let t):
            return .slotRecord(slotId: s, format: f, record: Self.rewritten(r, release), timestamp: t)
        case .snapshotSlot(let h, let s, let f, let rs):
            return .snapshotSlot(handle: h, slotId: s, format: f, records: rs.map { Self.rewritten($0, release) })
        default: return event
        }
    }

    nonisolated private static func swapped(_ records: [Record],
                                _ release: (String) -> (id: String, format: ImageEncoder.Format)?) -> [Record] {
        var answers: [String: (id: String, format: ImageEncoder.Format)?] = [:]
        func swap(_ wireframe: Wireframe) -> Wireframe {
            guard case .image(var image) = wireframe, let token = image.resourceId, ImageEncoder.isToken(token)
            else { return wireframe }
            let answer = answers[token] ?? release(token)
            answers[token] = .some(answer)
            image.resourceId = answer?.id
            image.mimeType = answer?.format.mimeType
            image.masked = nil
            return .image(image)
        }
        return records.map { record -> Record in
            switch record {
            case .fullSnapshot(let r):
                return .fullSnapshot(FullSnapshotRecord(timestamp: r.timestamp, width: r.width, height: r.height,
                                                        wireframes: r.wireframes.map(swap)))
            case .incremental(var r):
                r.adds = r.adds?.map { Add(wireframe: swap($0.wireframe), previousId: $0.previousId) }
                r.updates = r.updates?.map(swap)
                return .incremental(r)
            default: return record
            }
        }
    }

    nonisolated private static func tokens(in records: [Record]) -> Set<String> {
        var ids = Set<String>()
        func scan(_ wireframe: Wireframe) {
            if case .image(let image) = wireframe, let id = image.resourceId, ImageEncoder.isToken(id) { ids.insert(id) }
        }
        for record in records {
            switch record {
            case .fullSnapshot(let r): r.wireframes.forEach(scan)
            case .incremental(let r): r.adds?.forEach { scan($0.wireframe) }; r.updates?.forEach(scan)
            default: break
            }
        }
        return ids
    }

    nonisolated private static func flutterTokens(in records: [JSONValue]) -> Set<String> {
        var ids = Set<String>()
        for record in records {
            _ = mapImages(record) { if let id = flutterToken($0) { ids.insert(id) }; return $0 }
        }
        return ids
    }

    nonisolated private static func flutterToken(_ wireframe: JSONValue) -> String? {
        guard case .object(let o) = wireframe, o["type"] == .string("image"), case .string(let id)? = o["resourceId"],
              ImageEncoder.isFlutterToken(id) else { return nil }
        return id
    }

    nonisolated private static func mapImages(_ record: JSONValue, _ f: (JSONValue) -> JSONValue) -> JSONValue {
        guard case .object(var o) = record else { return record }
        for key in ["wireframes", "updates"] {
            if case .array(let a)? = o[key] { o[key] = .array(a.map(f)) }
        }
        if case .array(let adds)? = o["adds"] {
            o["adds"] = .array(adds.map { add in
                guard case .object(var a) = add, let wireframe = a["wireframe"] else { return add }
                a["wireframe"] = f(wireframe)
                return .object(a)
            })
        }
        return .object(o)
    }

    nonisolated private static func rewritten(_ record: JSONValue,
                                  _ release: (String) -> (id: String, format: ImageEncoder.Format)?) -> JSONValue {
        mapImages(record) { wireframe in
            guard case .object(var o) = wireframe, let token = flutterToken(wireframe) else { return wireframe }
            if let answer = release(token) {
                o["resourceId"] = .string(answer.id)
                o["mimeType"] = .string(answer.format.mimeType)
            } else {
                o["resourceId"] = nil
                o["mimeType"] = nil
                o["masked"] = nil
            }
            return .object(o)
        }
    }
}

struct EventSink: ResourceSink {
    let emit: (RecorderEvent) -> Void
    init(_ emit: @escaping (RecorderEvent) -> Void) { self.emit = emit }
    func write(hash: String, mimeType: String, bytes: Data) { emit(.resource(id: hash, mimeType: mimeType, bytes: bytes)) }
}
