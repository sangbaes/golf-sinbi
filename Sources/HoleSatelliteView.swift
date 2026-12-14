#if os(watchOS)
import SwiftUI
import CoreLocation

// watchOS 의 MapKit 은 위성(imagery) 스타일을 일반 지도로 폴백한다(애플 문서 명시).
// → 위성 타일을 직접 받아 그리는 커스텀 뷰. 크라운 줌 + 드래그 팬,
//   받은 타일은 디스크 캐시돼 한 번 본 홀은 오프라인에서도 보인다.

/// 웹메르카토르 타일 좌표 변환.
enum TileMath {
    /// 위경도 → 타일 좌표(소수부 포함).
    static func tileXY(lat: Double, lon: Double, zoom: Int) -> (x: Double, y: Double) {
        let n = pow(2.0, Double(zoom))
        let latR = max(-85.05, min(85.05, lat)) * .pi / 180
        let x = (lon + 180) / 360 * n
        let y = (1 - log(tan(latR) + 1 / cos(latR)) / .pi) / 2 * n
        return (x, y)
    }

    /// 타일 좌표 → 위경도.
    static func coord(x: Double, y: Double, zoom: Int) -> CLLocationCoordinate2D {
        let n = pow(2.0, Double(zoom))
        let lon = x / n * 360 - 180
        let lat = atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

/// 위성 타일 로더 — 메모리 캐시(앱 실행 중에만), 디스크 캐시는 MapConfig.diskCache 일 때만.
/// 공급자·키는 MapConfig(빌드 설정)에서 정한다.
actor TileCache {
    static let shared = TileCache()
    private var mem: [String: UIImage] = [:]

    init() {
        // 디스크 캐시를 쓰지 않는 설정이면 예전 버전이 남긴 타일 파일을 지운다.
        if !MapConfig.diskCache {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("tiles", isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func tile(z: Int, x: Int, y: Int) async -> UIImage? {
        let key = "\(z)/\(x)/\(y)"
        if let m = mem[key] { return m }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tiles/\(MapConfig.provider.rawValue)/\(z)/\(x)", isDirectory: true)
        let file = dir.appendingPathComponent("\(y).img")
        if MapConfig.diskCache, let d = try? Data(contentsOf: file), let ui = UIImage(data: d) {
            remember(key, ui); return ui
        }
        guard let url = MapConfig.tileURL(z: z, x: x, y: y),
              let (d, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let ui = UIImage(data: d) else { return nil }
        if MapConfig.diskCache {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? d.write(to: file)
        }
        remember(key, ui)
        return ui
    }

    private func remember(_ key: String, _ ui: UIImage) {
        if mem.count > 150 { mem.removeAll() }   // 대략적 상한 (타일 256² ≈ 수백 KB)
        mem[key] = ui
    }
}

/// 타일 1장.
private struct TileImageView: View {
    let z: Int, x: Int, y: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                Color(white: 0.1)
            }
        }
        .task(id: "\(z)/\(x)/\(y)") {
            image = await TileCache.shared.tile(z: z, x: x, y: y)
        }
    }
}

/// 홀 위성 보기 — 위성 타일 + 내 위치·그린 오버레이, 크라운 줌/드래그 팬.
struct HoleSatelliteView: View {
    let hole: Hole
    @ObservedObject var location: LocationManager

    @State private var zoom: Double = 17
    @State private var center = CLLocationCoordinate2D(latitude: 36.5, longitude: 127.9)
    @State private var dragStartCenter: CLLocationCoordinate2D?
    @State private var initialized = false

    private let minZoom = 14.0
    private let maxZoom = MapConfig.maxZoom   // 공급자 원본 해상도 한계

    private var green: CLLocationCoordinate2D { hole.green.center.clLocation.coordinate }

    private var centerDistance: Int? {
        location.location.map { Int($0.distance(from: hole.green.center.clLocation).rounded()) }
    }

    /// 지도 회전각(°): 내 위치→그린 방위가 화면 위쪽이 되도록. 위치 갱신 때만 바뀌므로
    /// 나침반 추적 회전과 달리 연산·전력 부담이 거의 없다.
    private var rotationDeg: Double {
        let from = location.location?.coordinate ?? hole.tee?.clLocation.coordinate
        guard let from else { return 0 }
        return -CLLocation(latitude: from.latitude, longitude: from.longitude)
            .bearing(to: hole.green.center.clLocation)
    }

    /// 화면 벡터 ↔ 회전 캔버스 벡터 변환(드래그 보정용).
    private func rotate(_ v: CGSize, by deg: Double) -> CGSize {
        let r = deg * .pi / 180
        return CGSize(width: v.width * cos(r) - v.height * sin(r),
                      height: v.width * sin(r) + v.height * cos(r))
    }

    var body: some View {
        GeometryReader { geo in
            let zi = Int(floor(zoom))
            let scale = pow(2.0, zoom - Double(zi))
            let tileSize = 256.0 * scale
            let c = TileMath.tileXY(lat: center.latitude, lon: center.longitude, zoom: zi)
            let w = geo.size.width, h = geo.size.height
            // 회전해도 모서리가 비지 않도록 캔버스는 화면 대각선 크기의 정사각형.
            let side = ceil((w * w + h * h).squareRoot())
            let count = Int(ceil(side / tileSize)) + 1
            let x0 = Int(floor(c.x - Double(count) / 2 - 0.5)), x1 = Int(ceil(c.x + Double(count) / 2))
            let y0 = Int(floor(c.y - Double(count) / 2 - 0.5)), y1 = Int(ceil(c.y + Double(count) / 2))
            let nMax = Int(pow(2.0, Double(zi))) - 1
            let rot = rotationDeg

            ZStack {
                Color.black
                ZStack {
                    // 타일
                    ForEach(y0...y1, id: \.self) { ty in
                        ForEach(x0...x1, id: \.self) { tx in
                            if tx >= 0, tx <= nMax, ty >= 0, ty <= nMax {
                                TileImageView(z: zi, x: tx, y: ty)
                                    .frame(width: tileSize, height: tileSize)
                                    .position(x: (Double(tx) + 0.5 - c.x) * tileSize + side / 2,
                                              y: (Double(ty) + 0.5 - c.y) * tileSize + side / 2)
                            }
                        }
                    }

                    // 내 위치 → 그린 점선
                    if let loc = location.location {
                        let p1 = screenPoint(loc.coordinate, c: c, tileSize: tileSize, side: side)
                        let p2 = screenPoint(green, c: c, tileSize: tileSize, side: side)
                        Path { p in p.move(to: p1); p.addLine(to: p2) }
                            .stroke(.yellow, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        ZStack {
                            Circle().fill(.blue.opacity(0.3)).frame(width: 20, height: 20)
                            Circle().fill(.blue).frame(width: 10, height: 10)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                        }
                        .position(p1)
                    }
                    // 그린 (아이콘은 반대 회전으로 똑바로 유지)
                    ZStack {
                        Circle().fill(.green.opacity(0.4)).frame(width: 22, height: 22)
                        Image(systemName: "flag.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .rotationEffect(.degrees(-rot))
                    .position(screenPoint(green, c: c, tileSize: tileSize, side: side))
                    // 티
                    if let tee = hole.tee {
                        Circle().fill(.white.opacity(0.85)).frame(width: 7, height: 7)
                            .position(screenPoint(tee.clLocation.coordinate, c: c, tileSize: tileSize, side: side))
                    }
                }
                .frame(width: side, height: side)
                .rotationEffect(.degrees(rot))
                .position(x: w / 2, y: h / 2)
            }
            .clipped()
            // 거리 오버레이 — 화면 위쪽, 반투명 캡슐 하나. 방향은 지도 자체가 보여준다.
            .overlay(alignment: .top) {
                Group {
                    if let d = centerDistance {
                        Text("\(d)m")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    } else {
                        Text("GPS…")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 2)
                .background(.black.opacity(0.38), in: Capsule())
            }
            .overlay(alignment: .bottomLeading) {
                Text(MapConfig.attribution)
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(3)
            }
            .gesture(
                DragGesture()
                    .onChanged { g in
                        let base = dragStartCenter ?? center
                        if dragStartCenter == nil { dragStartCenter = base }
                        let s = TileMath.tileXY(lat: base.latitude, lon: base.longitude, zoom: zi)
                        // 화면 드래그 방향을 캔버스 좌표로 역회전 보정.
                        let t = rotate(g.translation, by: -rot)
                        center = TileMath.coord(x: s.x - t.width / tileSize,
                                                y: s.y - t.height / tileSize,
                                                zoom: zi)
                    }
                    .onEnded { _ in dragStartCenter = nil }
            )
            .onTapGesture(count: 2) { fitCamera(size: geo.size) }
            .onAppear {
                if !initialized { initialized = true; fitCamera(size: geo.size) }
            }
        }
        .focusable(true)
        .digitalCrownRotation($zoom, from: minZoom, through: maxZoom, by: 0.05,
                              sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .ignoresSafeArea(edges: .bottom)
        .navigationTitle("\(hole.number)번홀")
    }

    private func screenPoint(_ coord: CLLocationCoordinate2D,
                             c: (x: Double, y: Double),
                             tileSize: Double, side: Double) -> CGPoint {
        let zi = Int(floor(zoom))
        let p = TileMath.tileXY(lat: coord.latitude, lon: coord.longitude, zoom: zi)
        return CGPoint(x: (p.x - c.x) * tileSize + side / 2,
                       y: (p.y - c.y) * tileSize + side / 2)
    }

    /// 내 위치(없으면 티)와 그린이 함께 보이도록 중심·줌을 맞춘다.
    private func fitCamera(size: CGSize) {
        let other = location.location?.coordinate ?? hole.tee?.clLocation.coordinate
        guard let other else { center = green; zoom = 17; return }
        center = CLLocationCoordinate2D(latitude: (green.latitude + other.latitude) / 2,
                                        longitude: (green.longitude + other.longitude) / 2)
        let dist = CLLocation(latitude: green.latitude, longitude: green.longitude)
            .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
        // 화면 짧은 변에 dist×1.5 가 들어가는 줌 (m/px = 40075017·cos(lat)/(256·2^z))
        let side = Double(min(size.width, size.height))
        let mpp = max(dist, 60) * 1.5 / side
        let z = log2(40_075_016.7 * cos(center.latitude * .pi / 180) / (256 * mpp))
        zoom = min(maxZoom, max(minZoom, z))
    }
}
#endif
