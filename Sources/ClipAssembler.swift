#if os(iOS)
import Foundation
import AVFoundation

/// 닫힌 청크 파일들에서 [from, to] 실시각 구간을 잘라 하나의 클립으로 내보낸다.
/// 같은 포맷 조각을 이어붙이는 것이라 passthrough(재인코딩 없음)로 즉시 끝난다.
enum ClipAssembler {

    /// 요청 구간을 덮는 닫힌 청크가 준비됐는지. (약간의 틈 0.5s 는 허용)
    static func ready(chunks: [ChunkRecorder.Chunk], from: Date, to: Date) -> Bool {
        let covering = relevant(chunks: chunks, from: from, to: to)
        guard !covering.isEmpty, covering.allSatisfy(\.closed) else { return false }
        guard let last = covering.last, let lastEnd = last.endDate, lastEnd >= to else { return false }
        return true
    }

    private static func relevant(chunks: [ChunkRecorder.Chunk], from: Date, to: Date) -> [ChunkRecorder.Chunk] {
        chunks
            .filter { c in
                let end = c.endDate ?? Date.distantFuture
                return end > from && c.startDate < to
            }
            .sorted { $0.startDate < $1.startDate }
    }

    /// 조립 실행. 완료는 메인에서 콜백(성공 여부, 실패 사유).
    static func assemble(chunks: [ChunkRecorder.Chunk], from: Date, to: Date,
                         output: URL, completion: @escaping (Bool, String?) -> Void) {
        let covering = relevant(chunks: chunks, from: from, to: to)
        guard !covering.isEmpty else {
            DispatchQueue.main.async { completion(false, "no covering chunks") }; return
        }

        let comp = AVMutableComposition()
        let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero

        for c in covering {
            let asset = AVURLAsset(url: c.url)
            // 청크 파일의 타임라인 0초 = c.startDate. 실시각 구간 → 파일 내 구간으로 변환.
            let startSec = max(0, from.timeIntervalSince(c.startDate))
            let endSec = min(asset.duration.seconds, to.timeIntervalSince(c.startDate))
            guard endSec > startSec else { continue }
            let range = CMTimeRange(start: CMTime(seconds: startSec, preferredTimescale: 600),
                                    end: CMTime(seconds: endSec, preferredTimescale: 600))
            if let v = asset.tracks(withMediaType: .video).first {
                try? vTrack?.insertTimeRange(range, of: v, at: cursor)
                if cursor == .zero { vTrack?.preferredTransform = v.preferredTransform }
            }
            if let a = asset.tracks(withMediaType: .audio).first {
                try? aTrack?.insertTimeRange(range, of: a, at: cursor)
            }
            cursor = CMTimeAdd(cursor, range.duration)
        }

        guard cursor.seconds > 0.5 else {
            DispatchQueue.main.async { completion(false, "empty composition (\(cursor.seconds)s)") }
            return
        }
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            DispatchQueue.main.async { completion(false, "no export session") }
            return
        }
        try? FileManager.default.removeItem(at: output)
        export.outputURL = output
        export.outputFileType = .mov
        export.exportAsynchronously {
            let ok = export.status == .completed
            let reason = ok ? nil : "export status \(export.status.rawValue): \(export.error?.localizedDescription ?? "?")"
            DispatchQueue.main.async { completion(ok, reason) }
        }
    }
}
#endif
