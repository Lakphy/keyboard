import Foundation

/// Sparse suffix lists from Tools/Language/rank.cpp, stored separately so
/// updating predictions does not require replacing the phonetic model.
struct ContinuationIndex: Sendable {
    private let file: Data
    private let shift: Int
    private let count: Int
    private let records: Int
    private let lists: Int

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 24 else { throw AssociationModel.Failure.corruptModel }
        let h = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            (0..<6).map { bytes.wordInt(4 * $0) }
        }
        guard h[0] == 0x3157424b, h[1] == data.count, (1...26).contains(h[2]),
              h[3] > 0, h[4] < data.count else { throw AssociationModel.Failure.corruptModel }
        shift = 64 - h[2]
        count = h[3]
        records = 24 + 4 * ((1 << h[2]) + 1)
        lists = records + count * 12
        guard lists == h[4] else { throw AssociationModel.Failure.corruptModel }
        file = data
    }

    /// The optional leading marker is only present at a known start of input.
    /// A missing or pruned list inherits the pre-interpolated shorter suffix.
    func lookup(_ history: UInt64) -> [String] {
        guard history != 0 else { return [] }
        return file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let length = 4 - (history.leadingZeroBitCount >> 4)
            var key = history | (AssociationModel.beginning << (16 * length))
            while key > 0 {
                let bucket = Int((key &* 0x9e3779b97f4a7c15) >> shift)
                let start = bytes.wordInt(24 + bucket * 4)
                let end = bytes.wordInt(28 + bucket * 4)
                guard end >= start, end <= count, end - start <= 128 else { return [] }
                for i in start..<end {
                    let p = records + i * 12
                    guard bytes.loadUnaligned(fromByteOffset: p, as: UInt64.self).littleEndian == key else { continue }
                    let pos = bytes.wordInt(p + 8)
                    guard pos >= lists, pos < bytes.count else { return [] }
                    let n = Int(bytes[pos])
                    guard (1...9).contains(n), pos + 1 + n * 4 <= bytes.count else { return [] }
                    var result = [String]()
                    result.reserveCapacity(n)
                    for j in 0..<n {
                        let packed = bytes.wordInt(pos + 1 + j * 4)
                        let a = packed >> 16, b = packed & 65535
                        guard (a == 0 || (0x4e00..<0xa000).contains(a)), (0x4e00..<0xa000).contains(b)
                            else { return [] }
                        var text = ""
                        if a != 0 { text.unicodeScalars.append(Unicode.Scalar(a)!) }
                        text.unicodeScalars.append(Unicode.Scalar(b)!)
                        result.append(text)
                    }
                    return result
                }
                key &= UInt64.max >> (((key.leadingZeroBitCount >> 4) + 1) * 16)
            }
            return []
        }
    }
}

private extension UnsafeRawBufferPointer {
    @inline(__always) func wordInt(_ offset: Int) -> Int {
        Int(loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
    }
}
