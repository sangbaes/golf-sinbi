import Foundation
import CoreLocation

/// CoreLocation 을 감싼 위치 제공자. 애플워치 자체 GPS 를 사용한다.
final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()

    @Published var location: CLLocation?
    @Published var authorizationStatus: CLAuthorizationStatus
    /// 진북 기준 시계방향 방위(도). 나침반 보정 전이면 nil.
    @Published var heading: CLLocationDirection?

    override init() {
        authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        // 골프 거리는 정확도가 중요하지만, 라운드(4~5시간) 내내 켜두므로 배터리 균형이 필요하다.
        // BestForNavigation(차량 내비용, 최대 소모) 대신 Best(≈5m) — 골프 거리/샷 위치엔 충분.
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone

        // 하드코딩 위치 모드: GPS/권한을 건너뛰고 고정 좌표를 현재 위치로 사용.
        if let fixed = DebugConfig.fixedLocation {
            location = fixed
            authorizationStatus = .authorizedWhenInUse
        }
    }

    /// 현재 GPS 수평 정확도(미터). 값이 클수록 부정확.
    var horizontalAccuracy: CLLocationAccuracy? {
        // 하드코딩 위치 모드에서는 정확도 개념이 없으므로 표시하지 않는다.
        guard DebugConfig.fixedLocation == nil else { return nil }
        guard let acc = location?.horizontalAccuracy, acc >= 0 else { return nil }
        return acc
    }

    func requestAuthorization() {
        guard DebugConfig.fixedLocation == nil else { return }
        manager.requestWhenInUseAuthorization()
    }

    func start() {
        // 하드코딩 위치 모드: GPS(위치)는 끄되, 방향(나침반)은 실제 기기 값을 쓴다.
        if let fixed = DebugConfig.fixedLocation {
            location = fixed
            if CLLocationManager.headingAvailable() {
                manager.startUpdatingHeading()
            }
            return
        }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // 하드코딩 위치 모드에서는 실제 GPS 를 켜지 않는다(고정 좌표가 덮이는 것 방지).
        guard DebugConfig.fixedLocation == nil else { return }
        authorizationStatus = manager.authorizationStatus
        if authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 고정 모드에서는 실제 GPS 값을 무시한다.
        guard DebugConfig.fixedLocation == nil else { return }
        guard let latest = locations.last else { return }
        location = latest
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // 정확도가 음수면 보정 필요/무효 상태.
        guard newHeading.headingAccuracy >= 0 else {
            heading = nil
            return
        }
        // trueHeading 은 위치 서비스가 켜져야 유효(-1). 없으면 자북 사용.
        heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // MVP: 무시. 다음 업데이트에서 회복되는 경우가 많다.
    }
}
