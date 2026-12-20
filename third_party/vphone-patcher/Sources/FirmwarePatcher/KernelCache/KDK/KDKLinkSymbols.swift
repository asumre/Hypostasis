// Cross-image names for stripped collections, from ipsw#1372 symbols.go.
import Foundation
import VPhonePatchKit

struct KDKLinkSymbols {
    var imports: [String: [KDKSymbol]] = [:]
    var exports: [String: [KDKSymbol]] = [:]
    var unresolved: [(String, UInt64)] = []

    static func loadKnown(_ data: Data) throws -> [UInt64: [String]] {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PatcherError.invalidFormat("invalid KDK symbol map") }
        var result: [UInt64: [String]] = [:]
        for (key, value) in raw {
            let address: UInt64? = if key.hasPrefix("0x") || key.hasPrefix("0X") {
                UInt64(key.dropFirst(2), radix: 16)
            } else if key.hasPrefix("0o") {
                UInt64(key.dropFirst(2), radix: 8)
            } else if key.hasPrefix("0b") {
                UInt64(key.dropFirst(2), radix: 2)
            } else if key.count > 1, key.first == "0" {
                UInt64(key, radix: 8)
            } else {
                UInt64(key)
            }
            guard let address, let names = (value as? [String]) ?? (value as? String).map({ [$0] }) else {
                throw PatcherError.invalidFormat("invalid symbol map entry: \(key)")
            }
            result[address] = names
        }
        return result
    }

    /// The 26.4 research kernel (`4AC4DD89-CA85-3468-A19C-F93898BCD4E3`) ships
    /// with a symbol map whose addresses sit below the real kernel and kext
    /// symbols. Donor kexts import those names, so an uncorrected map binds
    /// `_register_crypto_functions` to the wrong function, corecrypto never
    /// publishes its digest table, and `SHA1Init` faults while the platform
    /// UUID is built. `__TEXT` strings and `__BOOTDATA` in the same map are
    /// already correct.
    static func correctingResearchKernelSymbols(
        _ known: [UInt64: [String]], kernelcache: Data,
        references: [(kernelcache: Data, symbols: [UInt64: [String]])] = []
    ) throws -> [UInt64: [String]] {
        let collection = try KDKKernelCollection(kernelcache)
        let kernel = try collection.image("com.apple.kernel")
        guard let uuid = kernel.command(KDKMachO.lcUUID), uuid.bytes.count >= 24 else { return known }
        let id = KDKExtraction.uuidString(Array(uuid.bytes[8 ..< 24])).uppercased()
        guard id == "4AC4DD89-CA85-3468-A19C-F93898BCD4E3" else { return known }

        var corrected = known
        corrected = shifted(corrected, by: 0x5C000, into: kernel.segments.filter {
            ["__TEXT_EXEC", "__KLD", "__LAST", "__TEXT_BOOT_EXEC", "__DATA"].contains($0.name) && $0.memorySize > 0
        })
        corrected = shifted(corrected, by: 0x8010, into: kernel.segments.filter {
            $0.name == "__DATA_CONST" && $0.memorySize > 0
        })
        for reference in references {
            corrected = try correctingKextSymbols(corrected, research: collection, donor: reference.kernelcache, donorSymbols: reference.symbols)
        }
        return corrected
    }

    private static func shifted(
        _ known: [UInt64: [String]], by shift: UInt64, into segments: [KDKMachO.Segment]
    ) -> [UInt64: [String]] {
        var corrected: [UInt64: [String]] = [:]
        for (address, names) in known {
            let moved = address &+ shift
            let destination = segments.contains { $0.contains(moved) } ? moved : address
            corrected[destination, default: []].append(contentsOf: names)
        }
        return corrected
    }

    /// Research kexts kept in the mix export names at the addresses the donor
    /// build uses for the same functions. The shift is the one most unique
    /// instruction signatures agree on, then applied to every donor name in
    /// that segment. A single unique match can land on a different function
    /// with the same masked bytes.
    private static func correctingKextSymbols(
        _ known: [UInt64: [String]], research: KDKKernelCollection, donor payload: Data,
        donorSymbols: [UInt64: [String]]
    ) throws -> [UInt64: [String]] {
        let donor = try KDKKernelCollection(payload)
        let ranges = try segmentRanges(donor)
        var owner: [String: (String, String)] = [:]
        var donorAddress: [String: UInt64] = [:]
        for (address, names) in donorSymbols {
            guard let place = ranges.first(where: { $0.start <= address && address < $0.end && $0.id != "com.apple.kernel" }) else { continue }
            for name in names where owner[name] == nil {
                owner[name] = (place.id, place.segment)
                donorAddress[name] = address
            }
        }
        var namesAt: [String: [String: [String]]] = [:]
        for (name, place) in owner {
            namesAt[place.0, default: [:]][place.1, default: []].append(name)
        }
        var corrected = known
        var addressOf: [String: UInt64] = [:]
        for (address, names) in known {
            for name in names { addressOf[name] = address }
        }
        var moved = Set<String>()
        let researchIDs = Set(research.entries.map(\.identifier))
        for (identifier, segments) in namesAt where researchIDs.contains(identifier) {
            let image = try research.image(identifier)
            if let names = segments["__TEXT_EXEC"], let segment = image.segments.first(where: { $0.name == "__TEXT_EXEC" && $0.fileSize >= 32 }),
               let shift = textShift(names: names, research: research, segment: segment, donor: donor, donorAddress: donorAddress, addressOf: addressOf)
            {
                let pending = names.filter { !moved.contains($0) }
                corrected = apply(shift, names: pending, addressOf: &addressOf, known: corrected)
                moved.formUnion(pending)
            }
            if let names = segments["__TEXT"], let segment = image.segments.first(where: { $0.name == "__TEXT" && $0.fileSize >= 16 }),
               let shift = constantShift(names: names, research: research, segment: segment, donor: donor, donorAddress: donorAddress, addressOf: addressOf)
            {
                let pending = names.filter { !moved.contains($0) }
                corrected = apply(shift, names: pending, addressOf: &addressOf, known: corrected)
                moved.formUnion(pending)
            }
            for segmentName in ["__DATA_CONST", "__DATA"] {
                guard let names = segments[segmentName], let segment = image.segments.first(where: { $0.name == segmentName && $0.memorySize > 0 }),
                      let shift = dataShift(
                        identifier: identifier, segment: segment, research: research, donor: donor,
                        donorAddress: donorAddress, addressOf: addressOf, owner: owner
                      )
                else { continue }
                let pending = names.filter { !moved.contains($0) }
                corrected = apply(shift, names: pending, addressOf: &addressOf, known: corrected)
                moved.formUnion(pending)
            }
        }
        return corrected
    }

    private struct SegmentRange {
        var start: UInt64
        var end: UInt64
        var id: String
        var segment: String
    }

    private static func segmentRanges(_ collection: KDKKernelCollection) throws -> [SegmentRange] {
        var ranges: [SegmentRange] = []
        for entry in collection.entries {
            let image = try collection.image(entry.identifier)
            for segment in image.segments where segment.memorySize > 0 {
                ranges.append(.init(start: segment.address, end: segment.address &+ segment.memorySize, id: entry.identifier, segment: segment.name))
            }
        }
        return ranges
    }

    private static func apply(
        _ shift: UInt64, names: [String], addressOf: inout [String: UInt64], known: [UInt64: [String]]
    ) -> [UInt64: [String]] {
        var moving = Set(names)
        var corrected: [UInt64: [String]] = [:]
        for (address, present) in known {
            let stay = present.filter { !moving.contains($0) }
            let move = present.filter { moving.contains($0) }
            if !stay.isEmpty { corrected[address, default: []].append(contentsOf: stay) }
            if !move.isEmpty {
                let destination = address &+ shift
                corrected[destination, default: []].append(contentsOf: move)
                for name in move { addressOf[name] = destination }
            }
        }
        return corrected
    }

    private static func textShift(
        names: [String], research: KDKKernelCollection, segment: KDKMachO.Segment,
        donor: KDKKernelCollection, donorAddress: [String: UInt64], addressOf: [String: UInt64]
    ) -> UInt64? {
        guard let raw = try? research.read(Int(segment.fileSize), at: segment.address), raw.count >= 32 else { return nil }
        let bytes = mask(raw)
        var hitsAt: [[UInt8]: [Int]] = [:]
        var offset = 0
        while offset + 32 <= bytes.count {
            let key = Array(bytes[offset ..< offset + 32])
            if var hits = hitsAt[key] {
                if hits.count < 2 {
                    hits.append(offset)
                    hitsAt[key] = hits
                }
            } else {
                hitsAt[key] = [offset]
            }
            offset += 4
        }
        var counts: [UInt64: Int] = [:]
        for name in names {
            guard let donorAt = donorAddress[name], let mapAt = addressOf[name],
                  let signature = try? donor.read(32, at: donorAt), signature.count == 32,
                  let hits = hitsAt[mask(signature)], hits.count == 1
            else { continue }
            let shift = (segment.address + UInt64(hits[0])) &- mapAt
            counts[shift, default: 0] += 1
        }
        return agreedShift(counts)
    }

    private static func constantShift(
        names: [String], research: KDKKernelCollection, segment: KDKMachO.Segment,
        donor: KDKKernelCollection, donorAddress: [String: UInt64], addressOf: [String: UInt64]
    ) -> UInt64? {
        guard let bytes = try? research.read(Int(segment.fileSize), at: segment.address), bytes.count >= 16 else { return nil }
        var hitsAt: [[UInt8]: [Int]] = [:]
        var offset = 0
        while offset + 16 <= bytes.count {
            let key = Array(bytes[offset ..< offset + 16])
            if var hits = hitsAt[key] {
                if hits.count < 2 {
                    hits.append(offset)
                    hitsAt[key] = hits
                }
            } else {
                hitsAt[key] = [offset]
            }
            offset += 1
        }
        var counts: [UInt64: Int] = [:]
        for name in names {
            guard let donorAt = donorAddress[name], let mapAt = addressOf[name],
                  let signature = try? donor.read(16, at: donorAt), signature.count == 16, signature.contains(where: { $0 != 0 }),
                  let hits = hitsAt[signature], hits.count == 1
            else { continue }
            let shift = (segment.address + UInt64(hits[0])) &- mapAt
            counts[shift, default: 0] += 1
        }
        return agreedShift(counts)
    }

    /// One unique match is enough only when every unique match names the same
    /// shift. Otherwise the shift has to be the strict majority.
    private static func agreedShift(_ counts: [UInt64: Int]) -> UInt64? {
        let ranked = counts.sorted { $0.value > $1.value }
        guard let best = ranked.first else { return nil }
        if ranked.count == 1 { return best.key }
        guard best.value >= 2, best.value > ranked[1].value else { return nil }
        return best.key
    }

    private static func dataShift(
        identifier: String, segment: KDKMachO.Segment, research: KDKKernelCollection, donor: KDKKernelCollection,
        donorAddress: [String: UInt64], addressOf: [String: UInt64], owner: [String: (String, String)]
    ) -> UInt64? {
        guard let donorImage = try? donor.image(identifier),
              let donorSegment = donorImage.segments.first(where: { $0.name == segment.name && $0.memorySize > 0 })
        else { return nil }
        let constructors = owner.compactMap { name, place -> String? in
            place.0 == identifier && place.1 == "__TEXT_EXEC" && name.contains("MetaClass") ? name : nil
        }.sorted()
        for name in constructors {
            guard let researchFn = addressOf[name], let donorFn = donorAddress[name] else { continue }
            let researchTarget: UInt64?
            let donorTarget: UInt64?
            if segment.name == "__DATA" {
                researchTarget = materialized(in: research, at: researchFn, segment: segment)
                donorTarget = materialized(in: donor, at: donorFn, segment: donorSegment)
            } else {
                researchTarget = vtable(in: research, at: researchFn, segment: segment)
                donorTarget = vtable(in: donor, at: donorFn, segment: donorSegment)
            }
            guard let researchTarget, let donorTarget else { continue }
            let symbol = owner.first { $0.value.0 == identifier && donorAddress[$0.key] == donorTarget }?.key
                ?? owner.first { $0.value.0 == identifier && donorAddress[$0.key] == donorTarget &- 0x10 }?.key
            guard let symbol, let mapAt = addressOf[symbol], researchTarget >= mapAt else { continue }
            if segment.contains(researchTarget) { return researchTarget &- mapAt }
        }
        return nil
    }

    /// The first address a function materializes inside `segment`.
    private static func materialized(in collection: KDKKernelCollection, at function: UInt64, segment: KDKMachO.Segment) -> UInt64? {
        var registers: [UInt32: UInt64] = [:]
        for index in 0 ..< 40 {
            let pc = function + UInt64(index * 4)
            guard let raw = try? collection.read(4, at: pc), raw.count == 4 else { return nil }
            let insn = UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
            let rd = insn & 31
            let rn = (insn >> 5) & 31
            if insn & 0x9F00_0000 == 0x9000_0000 {
                let immlo = (insn >> 29) & 3
                let immhi = (insn >> 5) & 0x7FFFF
                var imm = Int64((immhi << 2) | immlo)
                if imm & (1 << 20) != 0 { imm -= 1 << 21 }
                registers[rd] = (pc & ~0xFFF) &+ UInt64(bitPattern: imm << 12)
            } else if insn & 0xFFC0_0000 == 0x9100_0000, let current = registers[rn] {
                let next = current &+ UInt64((insn >> 10) & 0xFFF)
                registers[rd] = next
                if segment.contains(next) { return next }
            }
        }
        return nil
    }

    /// The IOKit constructor materializes a vtable with `adrp`, `add`, `add #0x10`
    /// on one register.
    private static func vtable(in collection: KDKKernelCollection, at function: UInt64, segment: KDKMachO.Segment) -> UInt64? {
        var registers: [UInt32: UInt64] = [:]
        for index in 0 ..< 24 {
            let pc = function + UInt64(index * 4)
            guard let raw = try? collection.read(4, at: pc), raw.count == 4 else { return nil }
            let insn = UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
            let rd = insn & 31
            let rn = (insn >> 5) & 31
            if insn & 0x9F00_0000 == 0x9000_0000 {
                let immlo = (insn >> 29) & 3
                let immhi = (insn >> 5) & 0x7FFFF
                var imm = Int64((immhi << 2) | immlo)
                if imm & (1 << 20) != 0 { imm -= 1 << 21 }
                registers[rd] = (pc & ~0xFFF) &+ UInt64(bitPattern: imm << 12)
            } else if insn & 0xFFC0_0000 == 0x9100_0000, rd == rn, let current = registers[rn] {
                let imm = UInt64((insn >> 10) & 0xFFF)
                let next = current &+ imm
                registers[rd] = next
                if imm == 0x10, segment.contains(next) { return next }
            }
        }
        return nil
    }

    private static func mask(_ bytes: [UInt8]) -> [UInt8] {
        var masked = bytes
        var offset = 0
        while offset + 4 <= masked.count {
            var insn = UInt32(masked[offset]) | UInt32(masked[offset + 1]) << 8 | UInt32(masked[offset + 2]) << 16 | UInt32(masked[offset + 3]) << 24
            if insn & 0x9F00_0000 == 0x9000_0000 || insn & 0x9F00_0000 == 0x1000_0000 {
                insn &= 0x9F00_001F
            } else if insn & 0x7C00_0000 == 0x1400_0000 {
                insn &= 0xFC00_0000
            } else if insn & 0xFF00_0010 == 0x5400_0000 {
                insn &= 0xFF00_001F
            }
            masked[offset] = UInt8(insn & 0xFF)
            masked[offset + 1] = UInt8((insn >> 8) & 0xFF)
            masked[offset + 2] = UInt8((insn >> 16) & 0xFF)
            masked[offset + 3] = UInt8((insn >> 24) & 0xFF)
            offset += 4
        }
        return masked
    }
}

extension KDKKernelCollection {
    func plist(at address: UInt64, count: UInt64) throws -> [String: Any] {
        var data = try read(Int(count), at: address)
        while data.last == 0 {
            data.removeLast()
        }
        guard let result = try PropertyListSerialization.propertyList(from: Data(data), format: nil) as? [String: Any] else {
            throw PatcherError.invalidFormat("KDK metadata is not a dictionary plist")
        }
        return result
    }

    func prelinkInfo() throws -> [[String: Any]] {
        guard let segment = segments.first(where: { $0.name == "__PRELINK_INFO" }) else { throw PatcherError.invalidFormat("missing __PRELINK_INFO") }
        return try plist(at: segment.address, count: segment.fileSize)["_PrelinkInfoDictionary"] as? [[String: Any]] ?? []
    }
}

extension KDKRecovery {
    struct SymbolRange {
        var entry: String
        var index: UInt8
        var section: KDKMachO.Section
    }

    func synthesizeSymbols(references: [String: [KDKReference]], known: [UInt64: [String]] = [:]) throws -> KDKLinkSymbols {
        let kernelID = "com.apple.kernel"
        guard let kernel = images[kernelID], kernel.symbols.isEmpty else {
            throw PatcherError.invalidFormat("native KDK symbol synthesis requires a stripped kernel")
        }
        let infos = try collection.prelinkInfo()
        var ranges: [SymbolRange] = []
        for id in images.keys.sorted() {
            for (index, section) in images[id]!.sections.enumerated() where section.size > 0 {
                guard let ordinal = UInt8(exactly: index + 1) else { throw PatcherError.invalidFormat("too many Mach-O sections") }
                ranges.append(.init(entry: id, index: ordinal, section: section))
            }
        }
        ranges.sort { $0.section.address < $1.section.address }
        let starts = ranges.map(\.section.address)
        func lookup(_ address: UInt64) -> SymbolRange? {
            let i = starts.upperBound(address) - 1
            return i >= 0 && ranges[i].section.contains(address) ? ranges[i] : nil
        }
        var needs: [(String, UInt64)] = []
        for (id, refs) in references {
            var seen = Set<UInt64>()
            for ref in refs where ref.kind == 2 || ref.kind == 7 {
                guard let owner = lookup(ref.target), owner.entry != id, seen.insert(ref.target).inserted else { continue }
                needs.append((id, ref.target))
            }
        }
        needs.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        let functionStarts = functions.mapValues { $0.map(\.start).sorted() }
        func positionName(_ owner: SymbolRange, _ target: UInt64) -> String {
            func trim(_ name: String) -> String {
                String(name.drop(while: { $0 == "_" }))
            }
            let section = trim(owner.section.segmentName) + "." + trim(owner.section.name)
            if owner.section.flags & 0x8000_0400 != 0 {
                let functions = functionStarts[owner.entry] ?? [], i = functions.upperBound(target) - 1
                if i >= 0, functions[i] >= owner.section.address {
                    return section + ".f\(i)" + (functions[i] == target ? "" : "_" + String(target - functions[i], radix: 16))
                }
            }
            return section + ".d" + String(target - owner.section.address, radix: 16)
        }
        var sets: [[String: Any]] = [], fallback = ""
        if let section = kernel.sections.first(where: { $0.segmentName == "__LINKINFO" && $0.name == "__symbolsets" }) {
            let plist = try collection.plist(at: section.address, count: section.size)
            sets = plist["SymbolsSets"] as? [[String: Any]] ?? []
            fallback = (plist["WeakRefFallbackSymbol"] as? [String: Any])?["SymbolName"] as? String ?? ""
        }
        var setNames: [String: [String]] = [:], privatePrefixes: [String] = [], reserved = Set<String>()
        for set in sets {
            let id = set["CFBundleIdentifier"] as? String ?? ""
            for symbol in set["Symbols"] as? [[String: Any]] ?? [] {
                let name = symbol["SymbolName"] as? String ?? "", prefix = symbol["SymbolPrefix"] as? String ?? "", alias = symbol["AliasTarget"] as? String ?? ""
                if !prefix.isEmpty {
                    if id == "com.apple.kpi.private" {
                        privatePrefixes.append(prefix)
                    }
                } else if !alias.isEmpty {
                    reserved.insert(name)
                    reserved.insert(alias)
                } else if !name.isEmpty {
                    setNames[id, default: []].append(name)
                }
            }
        }
        if !fallback.isEmpty {
            reserved.insert(fallback)
        }
        var dependencies: [String: [String]] = [:]
        for info in infos {
            if let id = info["CFBundleIdentifier"] as? String, let libs = info["OSBundleLibraries"] as? [String: Any] {
                dependencies[id] = libs.keys.sorted()
            }
        }
        var deps: [String: [String]] = [:]
        for (id, direct) in dependencies {
            var seen: Set<String> = [id], queue = direct, index = 0, closure: [String] = []
            while index < queue.count {
                let dep = queue[index]
                index += 1
                if !seen.insert(dep).inserted {
                    continue
                }
                closure.append(dep)
                queue += dependencies[dep] ?? []
            }
            deps[id] = closure.sorted()
        }
        var result = KDKLinkSymbols(), defined: [String: UInt64] = [:], namesAt: [UInt64: [String]] = [:]
        func define(_ owner: SymbolRange, _ name: String, _ target: UInt64) {
            if defined[name] != nil {
                return
            }
            defined[name] = target
            namesAt[target, default: []].append(name)
            result.exports[owner.entry, default: []].append(.init(name: name, type: 0xF, sect: owner.index, desc: 0, value: target))
        }
        var knownOwners: [String: Set<String>] = [:]
        let knownAddresses = known.keys.filter { lookup($0) != nil }.sorted()
        for address in knownAddresses {
            let owner = lookup(address)!
            for name in known[address]! {
                knownOwners[name, default: []].insert(owner.entry)
            }
        }
        let textStart = kernel.sections.first { $0.segmentName == "__TEXT_EXEC" && $0.name == "__text" }?.address ?? 0
        for address in knownAddresses {
            let owner = lookup(address)!
            for name in known[address]! where !name.isEmpty && name != "_kmod_info" {
                if reserved.contains(name), address == textStart {
                    continue
                }
                if owner.entry != kernelID, knownOwners[name, default: []].count > 1 {
                    result.exports[owner.entry, default: []].append(.init(name: name, type: 0xE, sect: owner.index, desc: 0, value: address))
                } else {
                    define(owner, name, address)
                }
            }
        }
        func knownImport(_ importer: String, _ owner: SymbolRange, _ target: UInt64) -> String? {
            for name in known[target] ?? [] where defined[name] == target {
                if owner.entry != kernelID {
                    return name
                }
                for dep in deps[importer] ?? [] {
                    if setNames[dep, default: []].contains(name) {
                        return name
                    }
                    if dep == "com.apple.kpi.private", privatePrefixes.contains(where: { name.hasPrefix($0) }) {
                        return name
                    }
                }
            }
            return nil
        }
        func unique(_ name: String, _ target: UInt64) -> String {
            var candidate = name, suffix = 1
            while let address = defined[candidate], address != target {
                candidate = "\(name).\(suffix)"
                suffix += 1
            }
            return candidate
        }
        func vtable(_ name: String) -> Bool {
            name.hasPrefix("__ZTV") || name.contains("10gMetaClassE") || name.contains("10superClassE") || name.contains("9MetaClassE")
        }
        var nextName: [String: Int] = [:]
        for (importer, target) in needs {
            let owner = lookup(target)!
            var name = knownImport(importer, owner, target)
            if name == nil, owner.entry != kernelID {
                name = unique("_kc.\(owner.entry)." + positionName(owner, target), target)
            } else if name == nil {
                if deps[importer, default: []].contains("com.apple.kpi.private"), let prefix = privatePrefixes.first {
                    name = unique(prefix + "_kc." + positionName(owner, target), target)
                } else {
                    for candidate in namesAt[target] ?? [] {
                        for dep in deps[importer] ?? [] where setNames[dep, default: []].contains(candidate) {
                            name = candidate
                        }
                    }
                    for dep in deps[importer] ?? [] {
                        let names = setNames[dep] ?? []
                        while name == nil, nextName[dep, default: 0] < names.count {
                            let candidate = names[nextName[dep, default: 0]]
                            nextName[dep, default: 0] += 1
                            if defined[candidate] == nil, !reserved.contains(candidate), !vtable(candidate) {
                                name = candidate
                            }
                        }
                    }
                }
            }
            guard let name else { result.unresolved.append((importer, target))
                continue
            }
            if let other = defined[name], other != target {
                throw PatcherError.invalidFormat("ambiguous synthesized import \(name)")
            }
            define(owner, name, target)
            result.imports[importer, default: []].append(.init(name: name, type: 1, sect: 0, desc: 0, value: target))
        }
        if let text = kernel.sections.first(where: { $0.segmentName == "__TEXT_EXEC" && $0.name == "__text" }), let textOwner = lookup(text.address) {
            for name in reserved.sorted() {
                var isAliasTarget = false, aliasAddress: UInt64 = 0
                for set in sets {
                    for symbol in set["Symbols"] as? [[String: Any]] ?? [] where symbol["AliasTarget"] as? String == name {
                        isAliasTarget = true
                        if let alias = symbol["SymbolName"] as? String, let address = defined[alias], aliasAddress == 0, lookup(address)?.entry == kernelID {
                            aliasAddress = address
                        }
                    }
                }
                if let address = defined[name], lookup(address)?.entry == kernelID {
                    continue
                }
                if aliasAddress != 0, let owner = lookup(aliasAddress) {
                    if defined[name] != nil {
                        result.exports[kernelID, default: []].append(.init(name: name, type: 0xF, sect: owner.index, desc: 0, value: aliasAddress))
                    } else {
                        define(owner, name, aliasAddress)
                    }
                } else if isAliasTarget || name == fallback {
                    if defined[name] != nil {
                        result.exports[kernelID, default: []].append(.init(name: name, type: 0xF, sect: textOwner.index, desc: 0, value: text.address))
                    } else {
                        define(textOwner, name, text.address)
                    }
                }
            }
        }
        for info in infos {
            guard let id = info["CFBundleIdentifier"] as? String, images[id] != nil,
                  let number = info["_PrelinkKmodInfo"] as? NSNumber else { continue }
            let address = number.uint64Value
            if let owner = lookup(address), owner.entry == id {
                result.exports[id, default: []].append(.init(name: "_kmod_info", type: 0xF, sect: owner.index, desc: 0, value: address))
            }
        }
        for id in result.exports.keys {
            result.exports[id]!.sort { $0.name < $1.name }
        }
        for id in result.imports.keys {
            result.imports[id]!.sort { $0.name < $1.name }
        }
        return result
    }
}
