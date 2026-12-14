import SwiftUI
import CoreLocation

/// 홀 상세도 위에 내 위치(파란 점)와 그린까지의 연결선을 그린다.
/// 홀에 image(캘리브레이션 앵커)와 tee 좌표가 모두 있어야 표시된다.
struct HoleMapView: View {
    let hole: Hole
    @ObservedObject var location: LocationManager

    var body: some View {
        if let img = hole.image,
           let ui = Self.bundledImage(img.file),
           let tf = HoleImageTransform(hole: hole) {
            GeometryReader { geo in
                let scale = min(geo.size.width / img.w, geo.size.height / img.h)
                let dispW = img.w * scale
                let dispH = img.h * scale
                let ox = (geo.size.width - dispW) / 2
                let oy = (geo.size.height - dispH) / 2
                let greenPt = CGPoint(x: ox + img.green[0] * scale,
                                      y: oy + img.green[1] * scale)

                ZStack {
                    Image(uiImage: ui)
                        .resizable()
                        .frame(width: dispW, height: dispH)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)

                    if let loc = location.location {
                        let raw = tf.pixel(of: loc)
                        let me = CGPoint(x: ox + raw.x * scale, y: oy + raw.y * scale)
                        // 이미지 밖(맵 범위 밖)이면 가장자리에 붙여 표시
                        let clamped = CGPoint(x: min(max(me.x, ox + 5), ox + dispW - 5),
                                              y: min(max(me.y, oy + 5), oy + dispH - 5))
                        let offMap = abs(me.x - clamped.x) > 1 || abs(me.y - clamped.y) > 1

                        Path { p in
                            p.move(to: clamped)
                            p.addLine(to: greenPt)
                        }
                        .stroke(.white.opacity(0.85),
                                style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

                        Circle()
                            .fill(Color.blue)
                            .frame(width: 11, height: 11)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .opacity(offMap ? 0.45 : 1)
                            .position(clamped)
                    }
                }
            }
            .aspectRatio(img.w / max(img.h, 1), contentMode: .fit)
        }
    }

    /// 홀 이미지 로드: 사용자가 가져온 것(Documents/holemaps) 우선, 없으면 번들.
    /// (번들 리소스는 파일명이 루트에 평탄화되어 들어간다.)
    static func bundledImage(_ file: String) -> UIImage? {
        let imported = UserContent.holemapsDir.appendingPathComponent(file)
        if let ui = UIImage(contentsOfFile: imported.path) { return ui }
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: name,
                                        withExtension: ext.isEmpty ? "png" : ext) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}
