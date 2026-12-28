import Foundation

/// A clean HTTP EOF (even on a TS packet boundary) does not mean the segment
/// covers its EXTINF interval. Check video PES presentation timestamps before
/// handing the multiplexed audio and video to AVFoundation.
enum HLSSegment {
    static func covers(_ data: Data, duration: Double) -> Bool {
        guard duration.isFinite, duration > 0, !data.isEmpty, data.count % 188 == 0 else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            var first: Int64?
            var low: Int64 = 0
            var high: Int64 = 0
            for packet in stride(from: 0, to: bytes.count, by: 188) {
                guard bytes[packet] == 0x47, bytes[packet + 1] & 0x80 == 0 else { return false }
                let flags = bytes[packet + 3]
                guard bytes[packet + 1] & 0x40 != 0, flags & 0x10 != 0 else { continue }
                let adaptation = flags & 0x20 == 0 ? 0 : 1 + Int(bytes[packet + 4])
                let pes = packet + 4 + adaptation
                guard pes + 14 <= packet + 188,
                      bytes[pes] == 0, bytes[pes + 1] == 0, bytes[pes + 2] == 1,
                      bytes[pes + 3] & 0xf0 == 0xe0, bytes[pes + 7] & 0x80 != 0,
                      bytes[pes + 8] >= 5 else { continue }
                let p = pes + 9
                var pts = Int64((bytes[p] >> 1) & 7)
                pts = (pts << 8) | Int64(bytes[p + 1])
                pts = (pts << 7) | Int64(bytes[p + 2] >> 1)
                pts = (pts << 8) | Int64(bytes[p + 3])
                pts = (pts << 7) | Int64(bytes[p + 4] >> 1)
                if first == nil { first = pts }
                // 33-bit PTS wraps. B-frames can precede the previous PTS.
                let delta = ((pts - (first ?? pts)) << 31) >> 31
                low = min(low, delta)
                high = max(high, delta)
            }
            // EXTINF includes the last frame and can include audio padding.
            let span = Double(high - low) / 90_000
            return first != nil && span + min(0.35, duration / 2) >= duration
        }
    }
}
