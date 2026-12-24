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
import ObjectiveC

private typealias NameFreeFunc = @convention(c) (UnsafePointer<CChar>?) -> Void

@_silgen_name("swift_reflectionMirror_normalizedType")
private func _rmType<T>(_: T, type: Any.Type) -> Any.Type
@_silgen_name("swift_reflectionMirror_count")
private func _rmCount<T>(_: T, type: Any.Type) -> Int
@_silgen_name("swift_reflectionMirror_subscript")
private func _rmChild<T>(of: T, type: Any.Type, index: Int,
                         outName: UnsafeMutablePointer<UnsafePointer<CChar>?>,
                         outFreeFunc: UnsafeMutablePointer<NameFreeFunc?>) -> Any
@_silgen_name("swift_EnumCaseName")
private func _rmCase<T>(_ value: T) -> UnsafePointer<CChar>?
@_silgen_name("swift_getMetadataKind")
private func _rmKind(_: Any.Type) -> UInt
@_silgen_name("swift_reflectionMirror_recursiveCount")
private func _rmFieldCount(_: Any.Type) -> Int
@_silgen_name("swift_reflectionMirror_recursiveChildMetadata")
private func _rmFieldType(_: Any.Type, index: Int, fieldMetadata: UnsafeMutablePointer<FieldInfo>) -> Any.Type
@_silgen_name("swift_reflectionMirror_recursiveChildOffset")
private func _rmFieldOffset(_: Any.Type, index: Int) -> Int

private struct FieldInfo {
    var name: UnsafePointer<CChar>? = nil
    var free: NameFreeFunc? = nil
    var isStrong = true
    var isVar = false
    var slack = (0, 0)
}

private func read<F>(_: F.Type, _ p: UnsafeRawPointer) -> Any { p.assumingMemoryBound(to: F.self).pointee }

private protocol AnyOptional { var wrapped: Any? { get } }
extension Optional: AnyOptional { fileprivate var wrapped: Any? { map { $0 as Any } } }

@MainActor
enum Reflect {
    private struct Slot {
        let level: Any.Type; let index: Int
        var offset: Int?; var type: Any.Type?
    }
    private struct CaseKey: Hashable { let type: ObjectIdentifier; let name: UnsafePointer<CChar> }
    private static var slotCache: [ObjectIdentifier: [String: Slot]] = [:]
    private static var caseCache: [CaseKey: (name: String, hasPayload: Bool)] = [:]
    private static let classKind: UInt = 0, structKind: UInt = 0x200, enumKind: UInt = 0x201, optionalKind: UInt = 0x202,
                       existentialKind: UInt = 0x303
    private static let loadable: Set<UInt> = [0, 0x200, 0x201, 0x202, 0x203, 0x300, 0x301, 0x302, 0x304, 0x305, 0x306]

    static func field(_ value: Any?, _ name: String) -> Any? {
        guard let value else { return nil }
        let type = _rmType(value, type: Swift.type(of: value))
        guard let slot = slots(value, type)[name] else { return nil }
        if let offset = slot.offset, let fieldType = slot.type, let read = load(value, type, offset, fieldType) {
            return unwrap(read)
        }
        return unwrap(child(value, slot.level, slot.index))
    }

    static func has(_ value: Any?, _ name: String) -> Bool {
        guard let value else { return false }
        return slots(value, _rmType(value, type: Swift.type(of: value)))[name] != nil
    }

    static func path(_ value: Any?, _ names: String...) -> Any? { names.reduce(value) { field($0, $1) } }

    static func index(_ value: Any?, _ i: Int) -> Any? {
        guard let value else { return nil }
        let type = _rmType(value, type: Swift.type(of: value))
        guard i >= 0, i < _rmCount(value, type: type) else { return nil }
        return unwrap(child(value, type, i))
    }

    static func enumCase(_ value: Any?) -> (name: String, payload: Any?)? {
        guard let value else { return nil }
        let type = _rmType(value, type: Swift.type(of: value))
        let kind = _rmKind(type)
        guard kind == enumKind || kind == optionalKind, let name = _rmCase(value) else { return nil }
        let key = CaseKey(type: ObjectIdentifier(type), name: name)
        let known = caseCache[key] ?? (String(cString: name), _rmCount(value, type: type) > 0)
        caseCache[key] = known
        return (known.name, known.hasPayload ? unwrap(child(value, type, 0)) : nil)
    }

    private static func slots(_ value: Any, _ type: Any.Type) -> [String: Slot] {
        if let hit = slotCache[ObjectIdentifier(type)] { return hit }
        var out: [String: Slot] = [:]
        var level: Any.Type? = type
        while let current = level {
            for i in 0..<_rmCount(value, type: current) {
                var name: UnsafePointer<CChar>? = nil
                var free: NameFreeFunc? = nil
                _ = _rmChild(of: value, type: current, index: i, outName: &name, outFreeFunc: &free)
                if let name { let label = String(cString: name); if out[label] == nil { out[label] = Slot(level: current, index: i) } }
                free?(name)
            }
            level = _rmKind(current) == classKind ? (current as? AnyClass).flatMap(class_getSuperclass) : nil
            if let next = level, next == NSObject.self { level = nil }
        }
        if [structKind, classKind].contains(_rmKind(type)) {
            for i in 0..<_rmFieldCount(type) {
                var info = FieldInfo()
                let fieldType = _rmFieldType(type, index: i, fieldMetadata: &info)
                defer { info.free?(info.name) }
                guard let name = info.name else { continue }
                let fast = info.isStrong && loadable.contains(_rmKind(fieldType))
                let label = String(cString: name)
                out[label]?.offset = fast ? _rmFieldOffset(type, index: i) : nil
                out[label]?.type = fast ? fieldType : nil
            }
        }
        slotCache[ObjectIdentifier(type)] = out
        return out
    }

    private(set) static var subscriptReads = 0

    private static func child(_ value: Any, _ type: Any.Type, _ i: Int) -> Any {
        subscriptReads += 1
        var name: UnsafePointer<CChar>? = nil
        var free: NameFreeFunc? = nil
        let child = _rmChild(of: value, type: type, index: i, outName: &name, outFreeFunc: &free)
        free?(name)
        return child
    }

    private static func load(_ value: Any, _ type: Any.Type, _ offset: Int, _ fieldType: Any.Type) -> Any? {
        if _rmKind(type) == classKind {
            let object = value as AnyObject
            guard Swift.type(of: object) == type else { return nil }
            return withExtendedLifetime(object) {
                let base = UnsafeRawPointer(Unmanaged.passUnretained(object).toOpaque())
                func at<F>(_ f: F.Type) -> Any { read(f, base + offset) }
                return _openExistential(fieldType, do: at)
            }
        }
        func open<T>(_ v: T) -> Any? {
            guard T.self == type else { return nil }
            return withUnsafePointer(to: v) { p in
                func at<F>(_ f: F.Type) -> Any { read(f, UnsafeRawPointer(p) + offset) }
                return _openExistential(fieldType, do: at)
            }
        }
        return _openExistential(value, do: open)
    }

    private static func unwrap(_ value: Any) -> Any? {
        let kind = _rmKind(Swift.type(of: value))
        guard kind == optionalKind || kind == existentialKind, let optional = value as? AnyOptional else { return value }
        return optional.wrapped.flatMap(unwrap)
    }
}
