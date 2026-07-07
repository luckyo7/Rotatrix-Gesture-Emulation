//
//  MessagePack.swift
//  rotatrix-gestures
//
//  A small, dependency-free MessagePack codec. It only implements the subset of
//  the format that the OpenAxis wire protocol uses: maps with string keys,
//  strings, arrays, integers, floats/doubles, booleans and nil. That is enough
//  to encode every client->server message and decode every server->client one.
//

import Foundation

/// A decoded MessagePack value.
enum MP {
    case null
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case binary([UInt8])
    case array([MP])
    case map([(MP, MP)])

    // MARK: Convenience accessors

    var stringValue: String? {
        if case let .string(s) = self { return s }
        return nil
    }

    var intValue: Int64? {
        switch self {
        case let .int(v): return v
        case let .uint(v): return Int64(exactly: v)
        case let .double(v): return Int64(v)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .double(v): return v
        case let .int(v): return Double(v)
        case let .uint(v): return Double(v)
        default: return nil
        }
    }

    var arrayValue: [MP]? {
        if case let .array(a) = self { return a }
        return nil
    }

    /// Look up a value in a map by string key.
    subscript(_ key: String) -> MP? {
        guard case let .map(pairs) = self else { return nil }
        for (k, v) in pairs where k.stringValue == key {
            return v
        }
        return nil
    }

    /// The `"type"` field of a message map, if present.
    var messageType: String? { self["type"]?.stringValue }
}

enum MessagePackError: Error, CustomStringConvertible {
    case truncated
    case unsupported(UInt8)

    var description: String {
        switch self {
        case .truncated: return "MessagePack data ended unexpectedly"
        case let .unsupported(b): return String(format: "Unsupported MessagePack byte 0x%02x", b)
        }
    }
}

// MARK: - Decoding

enum MessagePack {

    static func decode(_ data: Data) throws -> MP {
        var decoder = Decoder(bytes: [UInt8](data))
        return try decoder.decodeValue()
    }

    private struct Decoder {
        let bytes: [UInt8]
        var pos = 0

        mutating func byte() throws -> UInt8 {
            guard pos < bytes.count else { throw MessagePackError.truncated }
            defer { pos += 1 }
            return bytes[pos]
        }

        mutating func bytes(_ n: Int) throws -> [UInt8] {
            guard pos + n <= bytes.count else { throw MessagePackError.truncated }
            defer { pos += n }
            return Array(bytes[pos ..< pos + n])
        }

        mutating func uint(_ n: Int) throws -> UInt64 {
            var v: UInt64 = 0
            for b in try bytes(n) { v = (v << 8) | UInt64(b) }
            return v
        }

        mutating func decodeValue() throws -> MP {
            let b = try byte()
            switch b {
            case 0x00...0x7f:
                return .uint(UInt64(b))                 // positive fixint
            case 0xe0...0xff:
                return .int(Int64(Int8(bitPattern: b))) // negative fixint
            case 0x80...0x8f:
                return try decodeMap(count: Int(b & 0x0f))
            case 0x90...0x9f:
                return try decodeArray(count: Int(b & 0x0f))
            case 0xa0...0xbf:
                return try decodeString(length: Int(b & 0x1f))
            case 0xc0:
                return .null
            case 0xc2:
                return .bool(false)
            case 0xc3:
                return .bool(true)
            case 0xc4:
                return try .binary(bytes(Int(try uint(1))))
            case 0xc5:
                return try .binary(bytes(Int(try uint(2))))
            case 0xc6:
                return try .binary(bytes(Int(try uint(4))))
            case 0xca:
                let bits = UInt32(try uint(4))
                return .double(Double(Float(bitPattern: bits)))
            case 0xcb:
                return .double(Double(bitPattern: try uint(8)))
            case 0xcc:
                return .uint(try uint(1))
            case 0xcd:
                return .uint(try uint(2))
            case 0xce:
                return .uint(try uint(4))
            case 0xcf:
                return .uint(try uint(8))
            case 0xd0:
                return .int(Int64(Int8(bitPattern: UInt8(try uint(1)))))
            case 0xd1:
                return .int(Int64(Int16(bitPattern: UInt16(try uint(2)))))
            case 0xd2:
                return .int(Int64(Int32(bitPattern: UInt32(try uint(4)))))
            case 0xd3:
                return .int(Int64(bitPattern: try uint(8)))
            case 0xd9:
                return try decodeString(length: Int(try uint(1)))
            case 0xda:
                return try decodeString(length: Int(try uint(2)))
            case 0xdb:
                return try decodeString(length: Int(try uint(4)))
            case 0xdc:
                return try decodeArray(count: Int(try uint(2)))
            case 0xdd:
                return try decodeArray(count: Int(try uint(4)))
            case 0xde:
                return try decodeMap(count: Int(try uint(2)))
            case 0xdf:
                return try decodeMap(count: Int(try uint(4)))
            default:
                throw MessagePackError.unsupported(b)
            }
        }

        mutating func decodeString(length: Int) throws -> MP {
            let raw = try bytes(length)
            return .string(String(decoding: raw, as: UTF8.self))
        }

        mutating func decodeArray(count: Int) throws -> MP {
            var items = [MP]()
            items.reserveCapacity(count)
            for _ in 0 ..< count { items.append(try decodeValue()) }
            return .array(items)
        }

        mutating func decodeMap(count: Int) throws -> MP {
            var pairs = [(MP, MP)]()
            pairs.reserveCapacity(count)
            for _ in 0 ..< count {
                let k = try decodeValue()
                let v = try decodeValue()
                pairs.append((k, v))
            }
            return .map(pairs)
        }
    }
}

// MARK: - Encoding

/// A value to serialize into a MessagePack message. This mirrors only the types
/// the client actually sends.
indirect enum MPOut {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MPOut])
    /// Encoded as a map. Order is preserved; keys are always strings.
    case map([(String, MPOut)])
}

extension MessagePack {

    static func encode(_ value: MPOut) -> Data {
        var out = [UInt8]()
        append(value, to: &out)
        return Data(out)
    }

    private static func append(_ value: MPOut, to out: inout [UInt8]) {
        switch value {
        case .null:
            out.append(0xc0)
        case let .bool(b):
            out.append(b ? 0xc3 : 0xc2)
        case let .int(i):
            appendInt(i, to: &out)
        case let .double(d):
            out.append(0xcb)
            appendBigEndian(d.bitPattern, byteCount: 8, to: &out)
        case let .string(s):
            appendString(s, to: &out)
        case let .array(items):
            appendArrayHeader(items.count, to: &out)
            for item in items { append(item, to: &out) }
        case let .map(pairs):
            appendMapHeader(pairs.count, to: &out)
            for (k, v) in pairs {
                appendString(k, to: &out)
                append(v, to: &out)
            }
        }
    }

    private static func appendInt(_ i: Int64, to out: inout [UInt8]) {
        if i >= 0 {
            let u = UInt64(i)
            if u <= 0x7f {
                out.append(UInt8(u))
            } else if u <= 0xff {
                out.append(0xcc); appendBigEndian(u, byteCount: 1, to: &out)
            } else if u <= 0xffff {
                out.append(0xcd); appendBigEndian(u, byteCount: 2, to: &out)
            } else if u <= 0xffff_ffff {
                out.append(0xce); appendBigEndian(u, byteCount: 4, to: &out)
            } else {
                out.append(0xcf); appendBigEndian(u, byteCount: 8, to: &out)
            }
        } else {
            if i >= -32 {
                out.append(UInt8(bitPattern: Int8(i)))
            } else if i >= -128 {
                out.append(0xd0); out.append(UInt8(bitPattern: Int8(i)))
            } else if i >= -32768 {
                out.append(0xd1); appendBigEndian(UInt64(UInt16(bitPattern: Int16(i))), byteCount: 2, to: &out)
            } else if i >= -2147483648 {
                out.append(0xd2); appendBigEndian(UInt64(UInt32(bitPattern: Int32(i))), byteCount: 4, to: &out)
            } else {
                out.append(0xd3); appendBigEndian(UInt64(bitPattern: i), byteCount: 8, to: &out)
            }
        }
    }

    private static func appendString(_ s: String, to out: inout [UInt8]) {
        let utf8 = Array(s.utf8)
        let n = utf8.count
        if n <= 31 {
            out.append(0xa0 | UInt8(n))
        } else if n <= 0xff {
            out.append(0xd9); out.append(UInt8(n))
        } else if n <= 0xffff {
            out.append(0xda); appendBigEndian(UInt64(n), byteCount: 2, to: &out)
        } else {
            out.append(0xdb); appendBigEndian(UInt64(n), byteCount: 4, to: &out)
        }
        out.append(contentsOf: utf8)
    }

    private static func appendArrayHeader(_ n: Int, to out: inout [UInt8]) {
        if n <= 15 {
            out.append(0x90 | UInt8(n))
        } else if n <= 0xffff {
            out.append(0xdc); appendBigEndian(UInt64(n), byteCount: 2, to: &out)
        } else {
            out.append(0xdd); appendBigEndian(UInt64(n), byteCount: 4, to: &out)
        }
    }

    private static func appendMapHeader(_ n: Int, to out: inout [UInt8]) {
        if n <= 15 {
            out.append(0x80 | UInt8(n))
        } else if n <= 0xffff {
            out.append(0xde); appendBigEndian(UInt64(n), byteCount: 2, to: &out)
        } else {
            out.append(0xdf); appendBigEndian(UInt64(n), byteCount: 4, to: &out)
        }
    }

    private static func appendBigEndian(_ value: UInt64, byteCount: Int, to out: inout [UInt8]) {
        for shift in stride(from: (byteCount - 1) * 8, through: 0, by: -8) {
            out.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }
}
