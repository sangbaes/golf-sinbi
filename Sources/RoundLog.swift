import Foundation
import CoreLocation

/// 구질 라벨 — 연습 모드에서 스크린골프 시뮬레이터 결과를 보고 사용자가 입력한다.
/// 궤도(plane shift) 분포를 라벨별로 비교해 개인 임계값을 캘리브레이션하는 데 쓴다.
enum ShotShape: String, Codable, CaseIterable {
    case straight, slice, hook, miss

    var korean: String {
        switch self {
        case .straight: return "스트레이트"
        case .slice:    return "슬라이스"
        case .hook:     return "훅"
        case .miss:     return "미스"
        }
    }
}

/// 클럽 종류 — 연습 시작 시(또는 도중) 선택, 샷마다 기록된다.
/// 클럽별 표준 궤도(들림·이탈)가 다르므로 분석의 기본 분할 축.
enum ClubType: String, Codable, CaseIterable {
    case driver, wood, utility, iron, wedge

    var korean: String {
        switch self {
        case .driver:  return "드라이버"
        case .wood:    return "우드"
        case .utility: return "유틸"
        case .iron:    return "아이언"
        case .wedge:   return "웨지"
        }
    }
}

/// 라운드 중 감지된 샷 1개 = 스윙 템포 + 그 순간의 위치 스냅샷.
/// 이동 경로는 기록하지 않는다 — 샷마다의 위치만으로 비거리·산포 분석이 가능하기 때문.
struct ShotRecord: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    // 스윙 템포
    let backswing: TimeInterval   // 테이크어웨이→탑
    let downswing: TimeInterval   // 탑→임팩트
    let peakAccelG: Double        // 임팩트 피크 가속도(g)
    // 스윙 궤도: 백스윙 평면 대비 다운스윙 평면의 각도 차(°). 부호는 수직축 기준
    // 틀어진 방향(해석은 라벨 데이터로 캘리브레이션). 측정 실패 시 nil.
    let planeShiftDeg: Double?
    // 스윙 평면 품질(2026-11 투어프로 피드백 반영 — 슬라이스 원인은 구간 간 차이가 아니라
    // 백스윙이 탑으로 가며 "들리는" 것): 각 구간이 자기 평면에 얼마나 붙어 있었는지.
    let backPlaneDevDeg: Double?   // 백스윙 평면 이탈(가중 RMS, °) — 작을수록 온플레인
    let downPlaneDevDeg: Double?   // 다운스윙 평면 이탈(°)
    let backLiftDeg: Double?       // 백스윙 들림: 후반 평면 기울기 − 전반(°). + = 들림
    // 스윙 아크(손목 궤도 반경, m): r = 구심가속도/ω² 추정. 절대값보다 다운↔팔로우 비교가 의미.
    let downArcM: Double?          // 다운스윙 아크
    let followArcM: Double?        // 팔로우스루 아크 — 다운보다 줄면 팔을 못 편 것
    // 구질 라벨 (연습 모드에서 스윙 직후 입력, 없으면 nil)
    var shape: ShotShape?
    // 사용 클럽 (연습 화면에서 선택 중이던 값, 없으면 nil)
    var club: ClubType?
    // 라운드 모드에서 기록 시 몇 번 홀 플레이 중이었는지 (연습장 등은 nil)
    let holeNumber: Int?
    // 위치 (GPS 미수신이면 nil)
    let lat: Double?
    let lon: Double?
    let horizontalAccuracy: Double?   // m, 값 클수록 부정확 (음수/무효면 nil)
    // 고도(m, 타원체 아님 — CLLocation.altitude). 수직 오차가 무효(≤0)면 nil.
    // 절대값보다 샷 간 고저차 용도. 구버전 기록에는 없음(nil).
    let altitudeM: Double?
    let verticalAccuracy: Double?
    // 기본 센서(100Hz) 기록 여부: 800Hz 고속 센서가 없는 워치(Series 4–7·SE 등)나 고속 스트림 오류 시 true.
    // 이때는 스윙 감지·위치·템포만 믿을 수 있어 임팩트 g·궤도·아크는 분석에서 뺀다. 구버전 기록은 nil(=고속).
    var basicSensor: Bool?

    var ratio: Double { backswing / max(downswing, 0.01) }

    /// 임팩트 g·궤도·아크를 분석에 써도 되는 기록인지(기본 센서 기록은 아님).
    var hasSwingAnalysis: Bool { basicSensor != true }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// 위치가 함께 잡혔는지.
    var isLocated: Bool { lat != nil && lon != nil }

    init(date: Date,
         backswing: TimeInterval,
         downswing: TimeInterval,
         peakAccelG: Double,
         planeShiftDeg: Double? = nil,
         backPlaneDevDeg: Double? = nil,
         downPlaneDevDeg: Double? = nil,
         backLiftDeg: Double? = nil,
         downArcM: Double? = nil,
         followArcM: Double? = nil,
         club: ClubType? = nil,
         holeNumber: Int? = nil,
         basicSensor: Bool? = nil,
         location: CLLocation?) {
        self.id = UUID()
        self.date = date
        self.backswing = backswing
        self.downswing = downswing
        self.peakAccelG = peakAccelG
        self.planeShiftDeg = planeShiftDeg
        self.backPlaneDevDeg = backPlaneDevDeg
        self.downPlaneDevDeg = downPlaneDevDeg
        self.backLiftDeg = backLiftDeg
        self.downArcM = downArcM
        self.followArcM = followArcM
        self.shape = nil
        self.club = club
        self.holeNumber = holeNumber
        self.basicSensor = basicSensor
        self.lat = location?.coordinate.latitude
        self.lon = location?.coordinate.longitude
        self.horizontalAccuracy = location.flatMap { $0.horizontalAccuracy >= 0 ? $0.horizontalAccuracy : nil }
        if let location, location.verticalAccuracy > 0 {
            self.altitudeM = location.altitude
            self.verticalAccuracy = location.verticalAccuracy
        } else {
            self.altitudeM = nil
            self.verticalAccuracy = nil
        }
    }
}

/// 한 라운드(또는 연습 세션)의 샷 기록. 아이폰에서 스코어 분석에 사용한다.
struct RoundLog: Codable, Identifiable, Hashable {
    let id: UUID
    let startedAt: Date
    var courseName: String?       // 코스명(있으면). 없으면 아이폰에서 좌표로 매칭.
    var shots: [ShotRecord]

    var locatedShotCount: Int { shots.lazy.filter(\.isLocated).count }

    init(id: UUID = UUID(), startedAt: Date, courseName: String? = nil, shots: [ShotRecord] = []) {
        self.id = id
        self.startedAt = startedAt
        self.courseName = courseName
        self.shots = shots
    }
}

/// 라운드 로그를 파일로 저장/로드한다. 워치는 캡처 중 저장하고, 이후 아이폰이 동기화해 읽는다.
/// 한 라운드 = Documents/rounds/<uuid>.json (샷마다 원자적으로 덮어쓴다 — 데이터 작아 부담 없음).
enum RoundStorage {
    static var roundsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("rounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(for id: UUID) -> URL {
        roundsDir.appendingPathComponent("\(id.uuidString).json")
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// 원자적 저장. 실패는 무시(다음 샷에서 다시 기록됨).
    static func save(_ round: RoundLog) {
        do {
            let data = try encoder.encode(round)
            try data.write(to: url(for: round.id), options: .atomic)
        } catch {
            // best-effort
        }
    }

    static func load(id: UUID) -> RoundLog? {
        guard let data = try? Data(contentsOf: url(for: id)) else { return nil }
        return try? decoder.decode(RoundLog.self, from: data)
    }

    // MARK: 삭제
    // 워치는 매 활성화마다 모든 라운드 파일을 재전송한다(멱등 동기화).
    // 파일만 지우면 다음 동기화 때 되살아나므로, 지운 ID 를 기억해 재수신을 차단한다.
    private static let deletedKey = "deletedRoundIDs"

    static func deletedIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: deletedKey) ?? [])
    }

    /// 수신 파일명(UUID.json)이 삭제된 라운드인지.
    static func isDeleted(fileName: String) -> Bool {
        deletedIDs().contains((fileName as NSString).deletingPathExtension)
    }

    static func delete(_ round: RoundLog) {
        try? FileManager.default.removeItem(at: url(for: round.id))
        var ids = deletedIDs()
        ids.insert(round.id.uuidString)
        UserDefaults.standard.set(Array(ids), forKey: deletedKey)
    }

    /// 저장된 모든 라운드(최근 시작순).
    static func allRounds() -> [RoundLog] {
        let files = (try? FileManager.default.contentsOfDirectory(at: roundsDir,
                                                                  includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(RoundLog.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }
}
