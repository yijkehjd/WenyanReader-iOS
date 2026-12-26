import Foundation

/// 纯 Swift 的 DEFLATE (RFC1951) 解压，避免任何第三方依赖
enum Inflater {
    struct BitReader {
        let bytes: [UInt8]
        var pos = 0
        init(_ data: Data) { bytes = [UInt8](data) }
        mutating func bit() -> Int? {
            guard pos < bytes.count * 8 else { return nil }
            let v = (bytes[pos / 8] >> (pos % 8)) & 1
            pos += 1
            return Int(v)
        }
        mutating func bits(_ n: Int) -> Int? {
            var v = 0
            for i in 0..<n { guard let b = bit() else { return nil }; v |= b << i }
            return v
        }
        mutating func alignByte() { pos = (pos + 7) / 8 * 8 }
    }

    struct Huffman {
        // key = (len << 16) | code
        var table: [Int: Int] = [:]
        init(_ lengths: [Int]) {
            var counts = [Int](repeating: 0, count: 16)
            for l in lengths where l > 0 { counts[l] += 1 }
            var code = 0
            var nextCode = [Int](repeating: 0, count: 16)
            for bits in 1...15 {
                code = (code + counts[bits - 1]) << 1
                nextCode[bits] = code
            }
            for (sym, l) in lengths.enumerated() where l > 0 {
                let c = nextCode[l]; nextCode[l] += 1
                table[(l << 16) | c] = sym
            }
        }
        func symbol(_ r: inout BitReader) -> Int? {
            var code = 0
            for len in 1...15 {
                guard let b = r.bit() else { return nil }
                code = (code << 1) | b
                if let s = table[(len << 16) | code] { return s }
            }
            return nil
        }
    }

    static let lengthBase = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258]
    static let lengthExtra = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0]
    static let distBase = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577]
    static let distExtra = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13]
    static let clOrder = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15]

    static func inflate(_ data: Data) -> Data? {
        var r = BitReader(data)
        var out = Data()
        while true {
            guard let final = r.bit(), let type = r.bits(2) else { return nil }
            if type == 0 {
                r.alignByte()
                guard let len = r.bits(16), let nlen = r.bits(16), (len ^ 0xffff) == nlen else { return nil }
                for _ in 0..<len { guard let b = r.bits(8) else { return nil }; out.append(UInt8(b)) }
            } else if type == 1 || type == 2 {
                var lit: Huffman, dist: Huffman
                if type == 1 {
                    var l = [Int](repeating: 0, count: 288)
                    for i in 0...143 { l[i] = 8 }
                    for i in 144...255 { l[i] = 9 }
                    for i in 256...279 { l[i] = 7 }
                    for i in 280...287 { l[i] = 8 }
                    lit = Huffman(l); dist = Huffman([Int](repeating: 5, count: 30))
                } else {
                    guard let hlit = r.bits(5), let hdist = r.bits(5), let hclen = r.bits(4) else { return nil }
                    var cl = [Int](repeating: 0, count: 19)
                    for i in 0..<(hclen + 4) { guard let v = r.bits(3) else { return nil }; cl[clOrder[i]] = v }
                    let clh = Huffman(cl)
                    var lengths: [Int] = []
                    let total = hlit + 257 + hdist + 1
                    while lengths.count < total {
                        guard let s = clh.symbol(&r) else { return nil }
                        if s < 16 { lengths.append(s) }
                        else if s == 16 {
                            guard let x = r.bits(2), let last = lengths.last else { return nil }
                            for _ in 0..<(x + 3) { lengths.append(last) }
                        } else if s == 17 {
                            guard let x = r.bits(3) else { return nil }
                            for _ in 0..<(x + 3) { lengths.append(0) }
                        } else {
                            guard let x = r.bits(7) else { return nil }
                            for _ in 0..<(x + 11) { lengths.append(0) }
                        }
                    }
                    lit = Huffman(Array(lengths.prefix(hlit + 257)))
                    dist = Huffman(Array(lengths.dropFirst(hlit + 257).prefix(hdist + 1)))
                }
                while true {
                    guard let sym = lit.symbol(&r) else { return nil }
                    if sym < 256 { out.append(UInt8(sym)) }
                    else if sym == 256 { break }
                    else {
                        let li = sym - 257
                        guard li < lengthBase.count, let ex = r.bits(lengthExtra[li]) else { return nil }
                        let len = lengthBase[li] + ex
                        guard let ds = dist.symbol(&r), ds < distBase.count, let dex = r.bits(distExtra[ds]) else { return nil }
                        let distance = distBase[ds] + dex
                        guard distance > 0, distance <= out.count else { return nil }
                        for _ in 0..<len { out.append(out[out.count - distance]) }
                    }
                }
            } else { return nil }
            if final == 1 { break }
        }
        return out
    }
}

/// 最小 ZIP 读取器：central directory + store/deflate，满足 EPUB 需求
enum MiniZIP {
    private static func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) }
    private static func u32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)
    }

    static func unzip(_ data: Data) -> [String: Data] {
        let b = [UInt8](data)
        guard b.count > 22 else { return [:] }
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 66000) {
            if u32(b, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return [:] }
        let count = u16(b, eocd + 10)
        var off = u32(b, eocd + 16)
        var out: [String: Data] = [:]
        for _ in 0..<count {
            guard off + 46 <= b.count, u32(b, off) == 0x02014b50 else { break }
            let method = u16(b, off + 10)
            let csize = u32(b, off + 20)
            let nlen = u16(b, off + 28), xlen = u16(b, off + 30), clen = u16(b, off + 32)
            let lho = u32(b, off + 42)
            let nameStart = off + 46
            guard nameStart + nlen <= b.count,
                  let name = String(bytes: b[nameStart..<(nameStart + nlen)], encoding: .utf8) else { break }
            var payload: Data?
            if lho + 30 <= b.count, u32(b, lho) == 0x04034b50 {
                let ln = u16(b, lho + 26), lx = u16(b, lho + 28)
                let start = lho + 30 + ln + lx
                if start + csize <= b.count {
                    let raw = Data(b[start..<(start + csize)])
                    if method == 0 { payload = raw }
                    else if method == 8 { payload = Inflater.inflate(raw) }
                }
            }
            if let p = payload { out[name] = p }
            off += 46 + nlen + xlen + clen
        }
        return out
    }
}
