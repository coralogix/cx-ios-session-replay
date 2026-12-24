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

protocol RecordPayload {
    var timestamp: Int { get }
}

@_spi(Plugin) public enum Record: Codable, Equatable {
    case fullSnapshot(FullSnapshotRecord)
    case incremental(IncrementalSnapshotRecord)
    case lifecycle(LifecycleRecord)
    case view(ViewMarkerRecord)
    case keyboard(KeyboardRecord)
    case touch(TouchRecord)

    package var timestamp: Int { payload.timestamp }

    func at(_ timestamp: Int) -> Record {
        switch self {
        case .fullSnapshot(var r): r.timestamp = timestamp; return .fullSnapshot(r)
        case .incremental(var r): r.timestamp = timestamp; return .incremental(r)
        case .lifecycle(var r): r.timestamp = timestamp; return .lifecycle(r)
        case .view(var r): r.timestamp = timestamp; return .view(r)
        case .keyboard(var r): r.timestamp = timestamp; return .keyboard(r)
        case .touch(var r): r.timestamp = timestamp; return .touch(r)
        }
    }

    private var payload: RecordPayload {
        switch self {
        case .fullSnapshot(let r): return r
        case .incremental(let r): return r
        case .lifecycle(let r): return r
        case .view(let r): return r
        case .keyboard(let r): return r
        case .touch(let r): return r
        }
    }

    private enum TypeKey: String, CodingKey { case type }

    public init(from decoder: Decoder) throws {
        let type = try decoder.container(keyedBy: TypeKey.self).decode(String.self, forKey: .type)
        switch type {
        case "full_snapshot": self = .fullSnapshot(try FullSnapshotRecord(from: decoder))
        case "incremental_snapshot": self = .incremental(try IncrementalSnapshotRecord(from: decoder))
        case "lifecycle": self = .lifecycle(try LifecycleRecord(from: decoder))
        case "view": self = .view(try ViewMarkerRecord(from: decoder))
        case "keyboard": self = .keyboard(try KeyboardRecord(from: decoder))
        case "touch": self = .touch(try TouchRecord(from: decoder))
        default:
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "unknown record type '\(type)'"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var typeContainer = encoder.container(keyedBy: TypeKey.self)
        switch self {
        case .fullSnapshot(let r): try typeContainer.encode("full_snapshot", forKey: .type); try r.encode(to: encoder)
        case .incremental(let r): try typeContainer.encode("incremental_snapshot", forKey: .type); try r.encode(to: encoder)
        case .lifecycle(let r): try typeContainer.encode("lifecycle", forKey: .type); try r.encode(to: encoder)
        case .view(let r): try typeContainer.encode("view", forKey: .type); try r.encode(to: encoder)
        case .keyboard(let r): try typeContainer.encode("keyboard", forKey: .type); try r.encode(to: encoder)
        case .touch(let r): try typeContainer.encode("touch", forKey: .type); try r.encode(to: encoder)
        }
    }
}

@_spi(Plugin) public struct FullSnapshotRecord: Codable, Equatable, RecordPayload {
    package var timestamp: Int
    package let width: Int
    package let height: Int
    package let wireframes: [Wireframe]

    package init(timestamp: Int, width: Int, height: Int, wireframes: [Wireframe]) {
        self.timestamp = timestamp; self.width = width; self.height = height; self.wireframes = wireframes
    }
}

@_spi(Plugin) public struct IncrementalSnapshotRecord: Codable, Equatable, RecordPayload {
    package var timestamp: Int
    package var adds: [Add]?
    package var removes: [Int]?
    package var updates: [Wireframe]?

    package init(timestamp: Int, adds: [Add]? = nil, removes: [Int]? = nil, updates: [Wireframe]? = nil) {
        self.timestamp = timestamp
        self.adds = adds
        self.removes = removes
        self.updates = updates
    }
}

@_spi(Plugin) public struct Add: Codable, Equatable {
    package var previousId: Int?
    package let wireframe: Wireframe

    package init(wireframe: Wireframe, previousId: Int? = nil) {
        self.wireframe = wireframe
        self.previousId = previousId
    }
}

@_spi(Plugin) public struct LifecycleRecord: Codable, Equatable, RecordPayload {
    package var timestamp: Int
    package let phase: String
}

@_spi(Plugin) public struct ViewMarkerRecord: Codable, Equatable, RecordPayload {
    package var timestamp: Int
    package let name: String
}

@_spi(Plugin) public struct KeyboardRecord: Codable, Equatable, RecordPayload {
    package var timestamp: Int
    package let visible: Bool
    package let height: Int
}

@_spi(Plugin) public enum TouchPhase: String, Codable, Equatable {
    case down, move, up
}

@_spi(Plugin) public struct TouchRecord: Codable, Equatable, RecordPayload {
    package var timestamp: Int
    package let phase: TouchPhase
    package let x: Double
    package let y: Double
}

@_spi(Engine) public protocol WireframePrimitive {
    var id: Int { get }
    var x: Double { get }
    var y: Double { get }
    var width: Double { get }
    var height: Double { get }
}

@_spi(Engine) public enum Wireframe: Codable, Equatable {
    case shape(ShapeWireframe)
    case text(TextWireframe)
    case image(ImageWireframe)
    case placeholder(PlaceholderWireframe)
    case foreignSlot(ForeignSlotWireframe)

    public var id: Int { primitive.id }
    public var x: Double { primitive.x }
    public var y: Double { primitive.y }
    public var width: Double { primitive.width }
    public var height: Double { primitive.height }

    private var primitive: WireframePrimitive {
        switch self {
        case .shape(let w): return w
        case .text(let w): return w
        case .image(let w): return w
        case .placeholder(let w): return w
        case .foreignSlot(let w): return w
        }
    }

    private enum TypeKey: String, CodingKey { case type }

    public init(from decoder: Decoder) throws {
        let type = try decoder.container(keyedBy: TypeKey.self).decode(String.self, forKey: .type)
        switch type {
        case "shape": self = .shape(try ShapeWireframe(from: decoder))
        case "text": self = .text(try TextWireframe(from: decoder))
        case "image": self = .image(try ImageWireframe(from: decoder))
        case "placeholder": self = .placeholder(try PlaceholderWireframe(from: decoder))
        case "foreignSlot": self = .foreignSlot(try ForeignSlotWireframe(from: decoder))
        default:
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "unknown wireframe type '\(type)'"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var typeContainer = encoder.container(keyedBy: TypeKey.self)
        switch self {
        case .shape(let w): try typeContainer.encode("shape", forKey: .type); try w.encode(to: encoder)
        case .text(let w): try typeContainer.encode("text", forKey: .type); try w.encode(to: encoder)
        case .image(let w): try typeContainer.encode("image", forKey: .type); try w.encode(to: encoder)
        case .placeholder(let w): try typeContainer.encode("placeholder", forKey: .type); try w.encode(to: encoder)
        case .foreignSlot(let w): try typeContainer.encode("foreignSlot", forKey: .type); try w.encode(to: encoder)
        }
    }
}

@_spi(Engine) public struct ShapeWireframe: Codable, Equatable, WireframePrimitive {
    public let id: Int
    public var x: Double
    public var y: Double
    public let width: Double
    public let height: Double
    public var backgroundColor: String?
    public var cornerRadius: Double?
    public var cornerRadii: [Double]?
    public var border: Border?
    public var masked: Bool?
    public var material: String?
    public var opacity: Double?
    public var clip: Clip?
    public var parentId: Int?
    public var role: String?

    public init(id: Int, x: Double, y: Double, width: Double, height: Double,
                backgroundColor: String? = nil, cornerRadius: Double? = nil, cornerRadii: [Double]? = nil,
                border: Border? = nil, masked: Bool? = nil, material: String? = nil,
                clip: Clip? = nil, parentId: Int? = nil, role: String? = nil) {
        self.id = id; self.x = x; self.y = y; self.width = width; self.height = height
        self.backgroundColor = backgroundColor; self.cornerRadius = cornerRadius
        self.cornerRadii = cornerRadii; self.border = border; self.masked = masked; self.material = material
        self.clip = clip; self.parentId = parentId; self.role = role
    }
}

@_spi(Engine) public struct Border: Codable, Equatable {
    public let width: Double
    public let color: String

    public init(width: Double, color: String) { self.width = width; self.color = color }
}

@_spi(Engine) public struct TextWireframe: Codable, Equatable, WireframePrimitive {
    public let id: Int
    public var x: Double
    public var y: Double
    public let width: Double
    public let height: Double
    public let text: String
    public var textColor: String?
    public var textSize: Double?
    public var textAlign: String?
    public var verticalAlign: String?
    public var fontWeight: String?
    public var italic: Bool?
    public var textDecoration: String?
    public var truncationMode: String?
    public var lineBreaks: [Int]?
    public var maxLineWidth: Int?
    public var lineHeight: Double?
    public var scrollX: Int?
    public var masked: Bool?
    public var opacity: Double?
    public var clip: Clip?
    public var parentId: Int?
    public var role: String?

    public init(id: Int, x: Double, y: Double, width: Double, height: Double, text: String,
                textColor: String? = nil, textSize: Double? = nil, textAlign: String? = nil,
                verticalAlign: String? = nil, fontWeight: String? = nil, italic: Bool? = nil,
                textDecoration: String? = nil, truncationMode: String? = nil, lineBreaks: [Int]? = nil,
                maxLineWidth: Int? = nil, lineHeight: Double? = nil, scrollX: Int? = nil, masked: Bool? = nil,
                clip: Clip? = nil, parentId: Int? = nil, role: String? = nil) {
        self.id = id; self.x = x; self.y = y; self.width = width; self.height = height; self.text = text
        self.textColor = textColor; self.textSize = textSize; self.textAlign = textAlign
        self.verticalAlign = verticalAlign; self.fontWeight = fontWeight; self.italic = italic
        self.textDecoration = textDecoration; self.truncationMode = truncationMode
        self.lineBreaks = lineBreaks; self.maxLineWidth = maxLineWidth; self.lineHeight = lineHeight
        self.scrollX = scrollX; self.masked = masked
        self.clip = clip; self.parentId = parentId; self.role = role
    }
}

@_spi(Engine) public struct ImageWireframe: Codable, Equatable, WireframePrimitive {
    public let id: Int
    public var x: Double
    public var y: Double
    public let width: Double
    public let height: Double
    public var resourceId: String?
    public var mimeType: String?
    public var scaleType: String?
    public var cornerRadius: Double?
    public var objectPosition: String?
    public var masked: Bool?
    public var opacity: Double?
    public var clip: Clip?
    public var parentId: Int?
    public var role: String?

    public init(id: Int, x: Double, y: Double, width: Double, height: Double,
                resourceId: String? = nil, mimeType: String? = nil, scaleType: String? = nil,
                cornerRadius: Double? = nil, objectPosition: String? = nil, masked: Bool? = nil,
                clip: Clip? = nil, parentId: Int? = nil, role: String? = nil) {
        self.id = id; self.x = x; self.y = y; self.width = width; self.height = height
        self.resourceId = resourceId; self.mimeType = mimeType; self.scaleType = scaleType
        self.cornerRadius = cornerRadius; self.objectPosition = objectPosition; self.masked = masked
        self.clip = clip; self.parentId = parentId; self.role = role
    }
}

@_spi(Engine) public struct PlaceholderWireframe: Codable, Equatable, WireframePrimitive {
    public let id: Int
    public var x: Double
    public var y: Double
    public let width: Double
    public let height: Double
    public let label: String
    public var masked: Bool?
    public var opacity: Double?
    public var clip: Clip?
    public var parentId: Int?
    public var role: String?

    public init(id: Int, x: Double, y: Double, width: Double, height: Double, label: String,
                masked: Bool? = nil, clip: Clip? = nil, parentId: Int? = nil, role: String? = nil) {
        self.id = id; self.x = x; self.y = y; self.width = width; self.height = height
        self.label = label; self.masked = masked
        self.clip = clip; self.parentId = parentId; self.role = role
    }
}

@_spi(Engine) public struct ForeignSlotWireframe: Codable, Equatable, WireframePrimitive {
    public let id: Int
    public var x: Double
    public var y: Double
    public let width: Double
    public let height: Double
    public let slotId: String
    public let sourceType: String
    public var label: String?
    public var opacity: Double?
    public var clip: Clip?
    public var parentId: Int?
    public var role: String?

    public init(id: Int, x: Double, y: Double, width: Double, height: Double,
                slotId: String, sourceType: String, label: String? = nil,
                clip: Clip? = nil, parentId: Int? = nil, role: String? = nil) {
        self.id = id; self.x = x; self.y = y; self.width = width; self.height = height
        self.slotId = slotId; self.sourceType = sourceType; self.label = label
        self.clip = clip; self.parentId = parentId; self.role = role
    }
}

@_spi(Engine) public struct Clip: Codable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}
