import SwiftUI

@main
struct GolfAssistApp: App {
    init() {
        // 워치↔폰 라운드 기록 동기화 시작 (양쪽 플랫폼 공통).
        SyncManager.shared.start()
        #if os(iOS)
        // 보관 정책: 보관 표시 없는 클립은 30일 뒤 실행 시점에 삭제.
        ClipStore.purgeExpired()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
