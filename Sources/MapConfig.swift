import Foundation

/// 위성 지도 타일 공급자 설정 — 빌드할 때 `Config/Local.xcconfig` 에서 정한다.
///
/// 공개 코드에는 지도 키가 들어 있지 않다. 앱을 빌드하는 사람이 자기 키를 발급받아 넣고,
/// 그 공급자의 이용 약관(출처 표기·저장 제한 등)을 직접 지킨다. 키가 없으면 지도 없이
/// 그린 거리만 표시한다(거리는 GPS 만으로 계산되므로 지도와 무관하게 동작).
///
/// Local.xcconfig 예:
///     MAP_PROVIDER = vworld
///     MAP_API_KEY = 발급받은-키
///     MAP_DISK_CACHE = NO
enum MapConfig {
    enum Provider: String {
        /// 브이월드(국토교통부) 영상지도 WMTS — 국내 전용, 무료, 인증키 필요.
        case vworld
        /// Esri World Imagery — ArcGIS Location Platform API 키 필요.
        case esri
        /// 지도 없음(거리만).
        case none
    }

    private static func info(_ key: String) -> String {
        let v = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return v.hasPrefix("$(") ? "" : v   // 치환되지 않은 빌드 변수는 빈 값 취급
    }

    static let apiKey = info("MapAPIKey")

    static let provider: Provider = {
        guard !apiKey.isEmpty else { return .none }
        return Provider(rawValue: info("MapProvider").lowercased()) ?? .none
    }()

    /// 타일을 디스크에 보관할지(오프라인용). 기본 NO —
    /// 브이월드·Esri 모두 약관상 타일 저장을 제한하므로, 공급자의 허락을 받은 경우에만 켠다.
    static let diskCache: Bool = info("MapDiskCache").uppercased() == "YES"

    static var isEnabled: Bool { provider != .none }

    /// 공급자 원본 해상도의 최대 줌.
    static var maxZoom: Double {
        switch provider {
        case .vworld: return 19
        case .esri, .none: return 18
        }
    }

    /// XYZ(웹 메르카토르, 위쪽 원점) 타일 주소.
    static func tileURL(z: Int, x: Int, y: Int) -> URL? {
        switch provider {
        case .vworld:
            return URL(string: "https://api.vworld.kr/req/wmts/1.0.0/\(apiKey)/Satellite/\(z)/\(y)/\(x).jpeg")
        case .esri:
            return URL(string: "https://ibasemaps-api.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/\(z)/\(y)/\(x)?token=\(apiKey)")
        case .none:
            return nil
        }
    }

    /// 지도 위에 항상 표시할 출처 문구(공급자 약관상 의무).
    static var attribution: String {
        switch provider {
        case .vworld: return "브이월드 · 국토교통부"
        case .esri: return "Powered by Esri · Esri, Vantor, Earthstar Geographics"
        case .none: return "지도 키 미설정 · 거리만 표시"
        }
    }
}
