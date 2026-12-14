import CoreLocation

/// 개발/시뮬레이터 테스트용 설정.
enum DebugConfig {
    /// 고정(하드코딩) 현재 위치.
    /// - 값이 있으면 실제 GPS 대신 이 좌표를 "현재 위치"로 사용한다(시뮬레이터에서 위치가
    ///   자꾸 초기화되는 문제를 피하기 위함).
    /// - 실기기/실사용 시에는 `nil` 로 바꾸면 애플워치 실제 GPS 를 사용한다.
    ///
    /// 현재 값: 실제 GPS 사용(실전 테스트). 시뮬레이터 고정이 필요하면 아래 좌표 줄로 되돌린다.
    /// static let fixedLocation: CLLocation? = CLLocation(latitude: 37.207482, longitude: 127.489975)  // 더반GC 2·9번 그린 중간점
    static let fixedLocation: CLLocation? = nil

    /// 실행 시 특정 홀의 상세 화면을 바로 띄운다(방향 화살표 등 확인용). 평소에는 nil.
    static let previewHoleNumber: Int? = nil
}
