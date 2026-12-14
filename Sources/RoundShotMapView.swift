#if os(iOS)
import SwiftUI
import MapKit

/// 라운드 복습용 샷 맵 — 위성 배경에 샷 위치와 진행 경로를 자동으로 그린다.
///
/// 분류는 12-13 라운드 분석에서 검증한 휴리스틱 그대로:
/// - 실샷 = 다음 위치 샷까지 20m 이상 이동(공이 날아감). 마지막 샷도 실샷 취급.
/// - 연습 스윙 = 제자리(20m 미만). 작은 점 + 점선으로만 표시.
/// 실선은 홀 번호별 색, 점선은 회색 — 라운드 흐름이 선만 따라가면 보인다.
struct RoundShotMapView: UIViewRepresentable {
    let shots: [ShotRecord]

    /// 아티팩트 지도와 같은 홀 팔레트(1~9 순환).
    static let holeColors: [UIColor] = [
        UIColor(red: 1.00, green: 0.32, blue: 0.32, alpha: 1),   // 1 빨강
        UIColor(red: 1.00, green: 0.70, blue: 0.00, alpha: 1),   // 2 주황
        UIColor(red: 1.00, green: 0.88, blue: 0.30, alpha: 1),   // 3 노랑
        UIColor(red: 0.49, green: 0.84, blue: 0.49, alpha: 1),   // 4 초록
        UIColor(red: 0.15, green: 0.78, blue: 0.85, alpha: 1),   // 5 청록
        UIColor(red: 0.35, green: 0.65, blue: 0.97, alpha: 1),   // 6 파랑
        UIColor(red: 0.75, green: 0.48, blue: 0.88, alpha: 1),   // 7 보라
        UIColor(red: 1.00, green: 0.54, blue: 0.36, alpha: 1),   // 8 주홍
        UIColor(red: 0.94, green: 0.38, blue: 0.57, alpha: 1),   // 9 분홍
    ]
    static func color(forHole h: Int?) -> UIColor {
        guard let h, h >= 1 else { return .white }
        return holeColors[(h - 1) % holeColors.count]
    }

    // MARK: 데이터 가공

    struct MapShot {
        let order: Int                    // 위치 잡힌 샷 중 순번(1부터)
        let shot: ShotRecord
        let coord: CLLocationCoordinate2D
        var moveM: Double?                // 다음 위치 샷까지 거리
        /// 공이 이동한 샷인지. 마지막 샷은 이동 거리를 알 수 없으니 실샷 취급.
        var isReal: Bool { moveM.map { $0 >= 20 } ?? true }
    }

    private var mapShots: [MapShot] {
        let located = shots
            .filter(\.isLocated)
            .sorted { $0.date < $1.date }
        var out: [MapShot] = located.enumerated().map {
            MapShot(order: $0.offset + 1, shot: $0.element, coord: $0.element.coordinate!, moveM: nil)
        }
        for i in 0..<max(out.count - 1, 0) {
            let a = CLLocation(latitude: out[i].coord.latitude, longitude: out[i].coord.longitude)
            let b = CLLocation(latitude: out[i + 1].coord.latitude, longitude: out[i + 1].coord.longitude)
            out[i].moveM = a.distance(from: b)
        }
        return out
    }

    // MARK: UIViewRepresentable

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.mapType = .satellite
        map.isRotateEnabled = true
        map.isPitchEnabled = false
        map.showsCompass = true
        rebuild(map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        // 라운드가 바뀌었을 때만 다시 그린다(같은 기록 상세 안에서는 정적).
        if context.coordinator.roundKey != roundKey {
            rebuild(map)
        }
    }

    private var roundKey: String { shots.first?.id.uuidString ?? "empty" }

    private func rebuild(_ map: MKMapView) {
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        let ms = mapShots
        guard ms.count >= 2 else { return }

        // 경로: 실샷 구간은 홀 색 실선, 나머지는 회색 점선
        for i in 0..<(ms.count - 1) {
            let a = ms[i], b = ms[i + 1]
            var coords = [a.coord, b.coord]
            let line = ShotPathLine(coordinates: &coords, count: 2)
            line.isFlight = a.isReal
            line.color = Self.color(forHole: a.shot.holeNumber)
            map.addOverlay(line)
        }
        // 샷 점
        for m in ms {
            map.addAnnotation(ShotAnnotation(m))
        }
        // 전체 샷이 들어오게 맞춤
        var rect = MKMapRect.null
        for m in ms {
            let p = MKMapPoint(m.coord)
            rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
        }
        map.setVisibleMapRect(rect,
                              edgePadding: UIEdgeInsets(top: 40, left: 30, bottom: 40, right: 30),
                              animated: false)
    }

    func makeCoordinator() -> Coordinator { Coordinator(roundKey: roundKey) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var roundKey: String
        init(roundKey: String) { self.roundKey = roundKey }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? ShotPathLine else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: line)
            if line.isFlight {
                r.strokeColor = line.color
                r.lineWidth = 3.5
            } else {
                r.strokeColor = UIColor.white.withAlphaComponent(0.55)
                r.lineWidth = 1.5
                r.lineDashPattern = [5, 5]
            }
            r.lineCap = .round
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let ann = annotation as? ShotAnnotation else { return nil }
            let id = ann.isReal ? "shot-real" : "shot-practice"
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: ann, reuseIdentifier: id)
            v.annotation = ann
            v.canShowCallout = true
            let size: CGFloat = ann.isReal ? 20 : 10
            v.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            v.layer.cornerRadius = size / 2
            v.layer.borderWidth = ann.isReal ? 1.5 : 2
            v.layer.borderColor = (ann.isReal ? UIColor.black.withAlphaComponent(0.6) : ann.color).cgColor
            v.backgroundColor = ann.isReal ? ann.color : UIColor.black.withAlphaComponent(0.35)
            v.subviews.forEach { $0.removeFromSuperview() }
            if ann.isReal {
                let label = UILabel(frame: v.bounds)
                label.text = "\(ann.order)"
                label.font = .systemFont(ofSize: 10, weight: .bold)
                label.textAlignment = .center
                label.textColor = .black
                v.addSubview(label)
            }
            v.displayPriority = ann.isReal ? .required : .defaultLow
            return v
        }
    }
}

/// 실선/점선 정보를 품은 경로 조각.
final class ShotPathLine: MKPolyline {
    var isFlight = false
    var color: UIColor = .white
}

/// 샷 하나의 지도 표시 + 콜아웃 내용.
final class ShotAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let order: Int
    let isReal: Bool
    let color: UIColor
    let title: String?
    let subtitle: String?

    init(_ m: RoundShotMapView.MapShot) {
        coordinate = m.coord
        order = m.order
        isReal = m.isReal
        color = RoundShotMapView.color(forHole: m.shot.holeNumber)
        var parts: [String] = ["#\(m.order)"]
        if let h = m.shot.holeNumber { parts.append("\(h)번홀") }
        if let c = m.shot.club { parts.append(c.korean) }
        if !m.isReal { parts.append("연습 스윙") }
        title = parts.joined(separator: " · ")
        var sub = RoundDetailView.timeFmt.string(from: m.shot.date)
        if m.isReal, let d = m.moveM { sub += String(format: " · 다음 샷까지 %.0fm", d) }
        subtitle = sub
    }
}
#endif
