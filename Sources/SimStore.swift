import Foundation

/// 스크린골프 시뮬레이터 화면에서 판독한 샷 결과.
/// 라운드 JSON 과 분리 저장 — 라운드 파일은 워치 재전송 시 덮어써지므로
/// 폰에서 생성한 데이터는 Documents/sim/<샷UUID>.json 에 따로 둔다.
struct SimResult: Codable {
    let shotID: UUID
    let date: Date
    /// 비거리(m) — 공이 멈춘 뒤 확정되므로 클립 마지막 프레임에서 읽는다.
    let carryM: Double?
    /// 데이터 바: 볼스피드(m/s), 발사각(°), 백스핀(rpm).
    var ballSpeedMs: Double?
    var launchDeg: Double?
    var backSpinRpm: Double?
    /// 방향각(°)·사이드스핀(rpm) — L 은 음수, R 은 양수.
    var directionDeg: Double?
    var sideSpinRpm: Double?
    /// 상세 패널의 클럽 패스 원문("인-아웃"/"아웃-인"/"스트레이트") — 궤도 캘리브레이션 정답지.
    var clubPath: String?
    /// 화면에 표시된 구질(스트레이트/슬라이스/훅/푸시/풀/드로우/페이드 및 조합).
    /// 구질 평가는 수동 입력 대신 이 판독값을 쓴다(2026-11-24 전환).
    var shapeText: String?
    /// 판독 원문(프레임별 데이터 바) — 매핑 검증용.
    let raw: String
}

enum SimStore {
    static var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = docs.appendingPathComponent("sim", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func url(for shotID: UUID) -> URL {
        dir.appendingPathComponent("\(shotID.uuidString).json")
    }

    static func save(_ r: SimResult) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(r) {
            try? data.write(to: url(for: r.shotID), options: .atomic)
        }
    }

    static func load(for shotID: UUID) -> SimResult? {
        guard let data = try? Data(contentsOf: url(for: shotID)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(SimResult.self, from: data)
    }
}
