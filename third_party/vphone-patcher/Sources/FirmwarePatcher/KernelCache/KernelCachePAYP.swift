// KernelCachePAYP.swift — Payload properties for a rebuilt kernel collection.
//
// iBoot and SPTM read a kernelcache IM4P's PAYP to place the image: load
// address, entry, and the read-only, SPTM, executable, boot, writable and
// linkedit ranges. Those ranges are the collection's own segment offsets.
// A mix that keeps the stock kernel's PAYP describes the wrong image, and
// iBoot rejects it as an invalid kernelcache.

import Foundation
import Img4tool
import VPhonePatchKit

enum KernelCachePAYP {
    /// The IM4P with PAYP rebuilt from `collection`, LZFSE-compressed the way
    /// Apple and kmutil ship a kernelcache. An image that already matches is
    /// returned unchanged. iBoot records the loaded size from that container;
    /// an uncompressed mix can start and still leave SPTM's first free page
    /// inside the kernelcache, and the first `pmap_enter` then fails.
    static func replacing(in im4pData: Data) throws -> Data {
        let im4p = try IM4P(im4pData)
        let collection = try im4p.payload()
        let payp = try encode(collection: collection)
        let compressed = im4pData.range(of: Data("bvx2".utf8)) != nil
        if compressed,
           let start = IM4PHandler.payloadPropertiesStart(in: im4pData),
           Data(im4pData[start...]) == payp
        {
            return im4pData
        }
        let rebuilt = try IM4P(
            fourcc: im4p.fourcc,
            description: im4p.description,
            payload: collection,
            compression: "lzfse",
        ).data
        return try IM4PHandler.appendingPayloadProperties(payp, to: rebuilt)
    }

    /// PAYP for `collection`, in the layout Apple writes for a fileset kernelcache.
    static func encode(collection: Data) throws -> Data {
        let image = try KDKKernelCollection(collection)
        func segment(_ name: String) throws -> KDKMachO.Segment {
            guard let segment = image.segments.first(where: { $0.name == name }) else {
                throw PatcherError.invalidFormat("the mixed kernelcache has no \(name) segment")
            }
            return segment
        }
        let text = try segment("__TEXT")
        let prelinkText = try segment("__PRELINK_TEXT")
        let dataConst = try segment("__DATA_CONST")
        let sptm = try segment("__DATA_SPTM")
        let exec = try segment("__TEXT_EXEC")
        let boot = try segment("__TEXT_BOOT_EXEC")
        let prelink = try segment("__PRELINK_INFO")
        let data = try segment("__DATA")
        let linkedit = try segment("__LINKEDIT")
        guard let thread = image.unixThread, thread.bytes.count >= 280 else {
            throw PatcherError.invalidFormat("the mixed kernelcache has no entry point")
        }
        let entry = thread.bytes.le(UInt64.self, 272)
        let values: [(String, UInt64)] = [
            ("kcbf", boot.fileOffset),
            ("kcbz", boot.fileSize),
            ("kcep", entry),
            ("kclf", linkedit.fileOffset),
            ("kclo", text.address),
            ("kclz", linkedit.fileSize),
            ("kcrf", 0),
            ("kcrz", sptm.fileOffset),
            ("kcsf", sptm.fileOffset),
            ("kcsz", sptm.fileSize),
            ("kcwf", prelink.fileOffset),
            ("kcwz", linkedit.fileOffset - prelink.fileOffset),
            ("kcxf", exec.fileOffset),
            ("kcxz", exec.fileSize),
        ]
        // The ranges have to tile the file the way the stock caches do.
        // A layout that does not is not one iBoot will map.
        let ordered = [text, prelinkText, dataConst, sptm, exec, boot, prelink, data, linkedit]
        let tiled = zip(ordered, ordered.dropFirst()).allSatisfy { current, next in
            current.fileOffset + current.fileSize == next.fileOffset
        }
        let placed = ordered.allSatisfy { $0.fileOffset == $0.address - text.address && $0.fileSize == $0.memorySize }
        guard text.fileOffset == 0, text.fileSize == 0x4000,
              tiled, placed,
              linkedit.fileOffset + linkedit.fileSize == UInt64(collection.count),
              entry >= boot.address, entry < boot.address + boot.memorySize
        else {
            throw PatcherError.invalidFormat(
                "the mixed kernelcache layout does not match its load properties"
                    + " (sptm 0x\(String(sptm.fileOffset, radix: 16))+0x\(String(sptm.fileSize, radix: 16))"
                    + " exec 0x\(String(exec.fileOffset, radix: 16))+0x\(String(exec.fileSize, radix: 16))"
                    + " boot 0x\(String(boot.fileOffset, radix: 16))+0x\(String(boot.fileSize, radix: 16))"
                    + " prelink 0x\(String(prelink.fileOffset, radix: 16))"
                    + " linkedit 0x\(String(linkedit.fileOffset, radix: 16))+0x\(String(linkedit.fileSize, radix: 16))"
                    + " entry 0x\(String(entry, radix: 16))"
                    + " boot vm 0x\(String(boot.address, radix: 16))+0x\(String(boot.memorySize, radix: 16))"
                    + " file \(collection.count))"
            )
        }
        return blob(values)
    }

    // Apple's PAYP is a SET of private-tagged key/integer pairs. The tag
    // bytes are the ones in the cloudOS kernelcache; only the integers change.
    private static let tags: [String: [UInt8]] = [
        "kcbf": [0xFF, 0x86, 0xDB, 0x8D, 0xC4, 0x66],
        "kcbz": [0xFF, 0x86, 0xDB, 0x8D, 0xC4, 0x7A],
        "kcep": [0xFF, 0x86, 0xDB, 0x8D, 0xCA, 0x70],
        "kclf": [0xFF, 0x86, 0xDB, 0x8D, 0xD8, 0x66],
        "kclo": [0xFF, 0x86, 0xDB, 0x8D, 0xD8, 0x6F],
        "kclz": [0xFF, 0x86, 0xDB, 0x8D, 0xD8, 0x7A],
        "kcrf": [0xFF, 0x86, 0xDB, 0x8D, 0xE4, 0x66],
        "kcrz": [0xFF, 0x86, 0xDB, 0x8D, 0xE4, 0x7A],
        "kcsf": [0xFF, 0x86, 0xDB, 0x8D, 0xE6, 0x66],
        "kcsz": [0xFF, 0x86, 0xDB, 0x8D, 0xE6, 0x7A],
        "kcwf": [0xFF, 0x86, 0xDB, 0x8D, 0xEE, 0x66],
        "kcwz": [0xFF, 0x86, 0xDB, 0x8D, 0xEE, 0x7A],
        "kcxf": [0xFF, 0x86, 0xDB, 0x8D, 0xF0, 0x66],
        "kcxz": [0xFF, 0x86, 0xDB, 0x8D, 0xF0, 0x7A],
    ]

    private static func blob(_ values: [(String, UInt64)]) -> Data {
        var items: [UInt8] = []
        for (key, value) in values {
            var sequence = ia5(key) + integer(value)
            sequence = [0x30] + length(sequence.count) + sequence
            let tag = tags[key]!
            items += tag + length(sequence.count) + sequence
        }
        let set: [UInt8] = [0x31] + length(items.count) + items
        let body = ia5("PAYP") + set
        let sequence: [UInt8] = [0x30] + length(body.count) + body
        return Data([0xA0] + length(sequence.count) + sequence)
    }

    private static func ia5(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        return [0x16] + length(bytes.count) + bytes
    }

    private static func integer(_ value: UInt64) -> [UInt8] {
        var body: [UInt8]
        if value == 0 {
            body = [0]
        } else {
            var rest = value
            var bytes: [UInt8] = []
            while rest > 0 {
                bytes.append(UInt8(rest & 0xFF))
                rest >>= 8
            }
            body = bytes.reversed()
            if body[0] & 0x80 != 0 { body.insert(0, at: 0) }
        }
        return [0x02] + length(body.count) + body
    }

    private static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var value = count
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.append(UInt8(value & 0xFF))
            value >>= 8
        }
        bytes.reverse()
        return [0x80 | UInt8(bytes.count)] + bytes
    }
}
