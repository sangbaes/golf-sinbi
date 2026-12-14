import Foundation
import CoreLocation
import CoreGraphics

/// 위경도 한 점. courses.json 의 각 좌표에 대응된다.
struct Coordinate: Codable, Hashable {
    let lat: Double
    let lon: Double

    var clLocation: CLLocation { CLLocation(latitude: lat, longitude: lon) }
}

/// 그린의 앞/중앙/뒤 세 지점. 핀 위치에 따라 실사용 거리가 달라지므로 3점을 둔다.
/// front/back 은 선택 사항 — 없으면(중앙만 찍은 경우) center 로 대체된다.
struct GreenPoints: Codable, Hashable {
    let center: Coordinate
    let front: Coordinate
    let back: Coordinate

    enum CodingKeys: String, CodingKey { case center, front, back }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        center = try c.decode(Coordinate.self, forKey: .center)
        front = try c.decodeIfPresent(Coordinate.self, forKey: .front) ?? center
        back = try c.decodeIfPresent(Coordinate.self, forKey: .back) ?? center
    }
}

/// 홀 상세도 이미지 + 지오레퍼런스 앵커 (편집기 캘리브레이션에서 생성).
/// 앵커는 이미지 원본 픽셀 좌표(x 오른쪽, y 아래)이고, GPS 쪽 대응점은
/// 홀의 green.center / tee 좌표다. 두 쌍으로 similarity 변환이 결정된다.
struct HoleImage: Codable, Hashable {
    let file: String          // 번들 리소스 파일명 (확장자 포함)
    let w: Double             // 이미지 원본 픽셀 크기
    let h: Double
    let green: [Double]       // [px, py] 이미지 위 그린 중앙
    let tee: [Double]         // [px, py] 이미지 위 티
}

struct Hole: Codable, Identifiable, Hashable {
    let number: Int
    let par: Int
    let green: GreenPoints
    /// 티박스 좌표 (선택). 1번홀 티는 라운드 시작 전 GPS 오차 점검 기준점으로 쓴다.
    let tee: Coordinate?
    /// 홀 상세도 (선택). tee 좌표와 함께 있어야 위치 표시가 가능하다.
    let image: HoleImage?

    var id: Int { number }
}

struct Course: Codable, Identifiable, Hashable {
    let name: String
    let holes: [Hole]

    var id: String { name }
}

extension CLLocation {
    /// 이 위치에서 대상 좌표를 향하는 진북 기준 방위각(0~360°, 시계방향).
    func bearing(to target: CLLocation) -> Double {
        let lat1 = coordinate.latitude * .pi / 180
        let lon1 = coordinate.longitude * .pi / 180
        let lat2 = target.coordinate.latitude * .pi / 180
        let lon2 = target.coordinate.longitude * .pi / 180
        let dLon = lon2 - lon1

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// GPS → 홀 이미지 픽셀 변환. 기준점 2쌍(그린 중앙, 티)으로 결정되는 similarity 변환
/// (회전+축척+이동). 지상 좌표(동=x, 북=y, m)와 이미지 좌표(y 아래쪽 증가) 사이의
/// 거울상 차이를 맞추기 위해 이미지 y 를 뒤집은 복소평면에서 계산한다.
struct HoleImageTransform {
    private let aRe, aIm, bRe, bIm: Double
    private let lat0, lon0, mPerLon: Double
    private static let mPerLat = 110_540.0

    init?(hole: Hole) {
        guard let img = hole.image, img.green.count >= 2, img.tee.count >= 2,
              let tee = hole.tee else { return nil }
        lat0 = hole.green.center.lat
        lon0 = hole.green.center.lon
        mPerLon = 111_320.0 * cos(lat0 * .pi / 180)
        // 지상 기준점: 그린 중앙 = 원점, 티 = z (m)
        let zRe = (tee.lon - lon0) * mPerLon
        let zIm = (tee.lat - lat0) * Self.mPerLat
        // 이미지 기준점 (y 뒤집음)
        let gRe = img.green[0], gIm = -img.green[1]
        let dRe = img.tee[0] - gRe, dIm = -img.tee[1] - gIm
        let den = zRe * zRe + zIm * zIm
        guard den > 1 else { return nil }   // 티와 그린이 사실상 같은 점 → 변환 불능
        // a = (tPx - gPx) / z  (복소 나눗셈), b = gPx
        aRe = (dRe * zRe + dIm * zIm) / den
        aIm = (dIm * zRe - dRe * zIm) / den
        bRe = gRe
        bIm = gIm
    }

    /// 현재 위치 → 이미지 원본 픽셀 좌표 (이미지 밖이면 범위를 벗어난 값이 나온다).
    func pixel(of location: CLLocation) -> CGPoint {
        let zRe = (location.coordinate.longitude - lon0) * mPerLon
        let zIm = (location.coordinate.latitude - lat0) * Self.mPerLat
        let wRe = aRe * zRe - aIm * zIm + bRe
        let wIm = aRe * zIm + aIm * zRe + bIm
        return CGPoint(x: wRe, y: -wIm)
    }
}

/// 그린 한 홀에 대한 현재 위치 기준 거리(미터).
struct HoleDistances {
    let front: Int
    let center: Int
    let back: Int

    init(from location: CLLocation, to green: GreenPoints) {
        front = Int(location.distance(from: green.front.clLocation).rounded())
        center = Int(location.distance(from: green.center.clLocation).rounded())
        back = Int(location.distance(from: green.back.clLocation).rounded())
    }
}
