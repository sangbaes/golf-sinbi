import Foundation

/// 스윙 클립 파일 저장소 — Documents/clips/<shotUUID>.mov.
/// 파일명 = 샷 UUID 라서 라운드 JSON 이 나중에 동기화돼도 id 로 바로 연결된다.
enum ClipStore {
    static var clipsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(for shotID: UUID) -> URL {
        clipsDir.appendingPathComponent("\(shotID.uuidString).mov")
    }

    static func exists(for shotID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: shotID).path)
    }

    /// 모든 클립(최근 수정순).
    static func allClips() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: clipsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.pathExtension == "mov" }
            .sorted { (mtime($0) ?? .distantPast) > (mtime($1) ?? .distantPast) }
    }

    static func mtime(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    // MARK: - 보관 정책
    // 보관 표시(<uuid>.keep 마커 파일)가 없는 클립은 30일 뒤 앱 실행 시 삭제된다.

    private static func keepMarker(for clip: URL) -> URL {
        clip.deletingPathExtension().appendingPathExtension("keep")
    }

    static func isKept(_ clip: URL) -> Bool {
        FileManager.default.fileExists(atPath: keepMarker(for: clip).path)
    }

    static func setKept(_ clip: URL, _ kept: Bool) {
        let marker = keepMarker(for: clip)
        if kept {
            try? Data().write(to: marker)
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    /// 보관 표시 없는 오래된 클립 삭제. 앱 실행 시 호출. 삭제된 개수 반환.
    @discardableResult
    static func purgeExpired(olderThanDays days: Int = 30) -> Int {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        var removed = 0
        for clip in allClips() where !isKept(clip) {
            if let m = mtime(clip), m < cutoff {
                try? FileManager.default.removeItem(at: clip)
                removed += 1
            }
        }
        return removed
    }
}
