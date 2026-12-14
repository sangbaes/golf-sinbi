import Foundation
#if canImport(WatchConnectivity)
import WatchConnectivity

/// 워치→폰 라운드 기록 동기화 (WatchConnectivity).
///
/// - 워치: 저장된 라운드 JSON 을 파일 전송 큐에 올린다. 폰이 꺼져 있거나 멀어도
///   시스템이 큐를 들고 있다가 다음 연결 때 백그라운드로 전달한다(필드에서 안전).
/// - 폰: 받은 파일을 Documents/rounds 에 저장한다 → 기록 화면이 읽는다.
/// - 파일명 = 라운드 UUID 라서 중복 전송돼도 같은 파일을 덮어쓸 뿐이다(멱등).
final class SyncManager: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = SyncManager()

    /// 워치: 전송 대기 중인 파일 수. 폰: 수신 누적 수(기록 화면 갱신 트리거).
    @Published var pendingCount = 0
    @Published var receivedCount = 0

    private override init() { super.init() }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession,
                 activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        #if os(watchOS)
        DispatchQueue.main.async { self.syncAll() }
        #endif
        #if os(iOS)
        // 가져온 코스·홀맵을 워치에 밀어 넣는다(멱등).
        DispatchQueue.main.async { self.sendUserContentToWatch() }
        #endif
    }

    #if os(watchOS)
    /// 스윙 감지 즉시 폰에 알린다 — 스윙 캠이 롤링 버퍼에서 클립을 잘라내는 트리거.
    /// 폰 앱이 포그라운드(reachable)면 즉시 메시지, 아니면 userInfo 큐로 폴백.
    func sendSwingTrigger(shotID: UUID, impact: Date, club: ClubType?) {
        let s = WCSession.default
        guard s.activationState == .activated else { return }
        var payload: [String: Any] = ["type": "swing",
                                      "shot": shotID.uuidString,
                                      "impact": impact.timeIntervalSince1970]
        if let club { payload["club"] = club.rawValue }
        if s.isReachable {
            s.sendMessage(payload, replyHandler: nil) { _ in s.transferUserInfo(payload) }
        } else {
            s.transferUserInfo(payload)
        }
    }

    /// 모든 라운드 파일을 전송 큐에 올린다(이미 큐에 있는 것은 건너뜀).
    /// 호출 시점: 세션 활성화 직후, 라운드/연습 종료 시.
    func syncAll() {
        let s = WCSession.default
        guard s.activationState == .activated else { return }
        let inFlight = Set(s.outstandingFileTransfers.map { $0.file.fileURL.lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(
            at: RoundStorage.roundsDir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" && !inFlight.contains(f.lastPathComponent) {
            s.transferFile(f, metadata: ["kind": "round"])
        }
        pendingCount = s.outstandingFileTransfers.count
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        DispatchQueue.main.async { self.pendingCount = session.outstandingFileTransfers.count }
    }

    /// 폰이 보낸 코스/홀맵 파일 수신 → 로컬 저장 후 코스 목록 갱신.
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        let kind = file.metadata?["kind"] as? String
        let dest: URL
        switch kind {
        case "course":  dest = UserContent.coursesDir.appendingPathComponent(file.fileURL.lastPathComponent)
        case "holemap": dest = UserContent.holemapsDir.appendingPathComponent(file.fileURL.lastPathComponent)
        default: return
        }
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: file.fileURL, to: dest)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: UserContent.updatedNote, object: nil)
        }
    }
    #endif

    #if os(iOS)
    /// 스윙 트리거 수신 핸들러 — 스윙 캠이 녹화 중일 때 설정한다(메인에서 호출됨).
    var swingTrigger: ((UUID, Date, ClubType?) -> Void)?

    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleTrigger(message)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleTrigger(userInfo)
    }

    private func handleTrigger(_ payload: [String: Any]) {
        guard payload["type"] as? String == "swing",
              let idStr = payload["shot"] as? String,
              let id = UUID(uuidString: idStr),
              let t = payload["impact"] as? TimeInterval else { return }
        let club = (payload["club"] as? String).flatMap(ClubType.init(rawValue:))
        DispatchQueue.main.async {
            self.swingTrigger?(id, Date(timeIntervalSince1970: t), club)
        }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // 이 콜백이 끝나면 임시 파일이 삭제되므로 즉시 영구 위치로 복사한다.
        // kind 없는 파일은 구버전 워치의 라운드 기록(하위 호환).
        let kind = (file.metadata?["kind"] as? String) ?? "round"
        guard kind == "round" else { return }
        // 사용자가 지운 라운드는 다시 받지 않는다(워치는 전 파일을 재전송하므로).
        guard !RoundStorage.isDeleted(fileName: file.fileURL.lastPathComponent) else { return }
        let dest = RoundStorage.roundsDir.appendingPathComponent(file.fileURL.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: file.fileURL, to: dest)
        DispatchQueue.main.async { self.receivedCount += 1 }
    }

    /// 가져온 코스·홀맵 전체를 워치로 전송(파일명 기준 멱등 — 중복 전송돼도 덮어쓸 뿐).
    /// 호출 시점: 세션 활성화 직후, 코스/이미지 가져오기 직후.
    func sendUserContentToWatch() {
        let s = WCSession.default
        guard s.activationState == .activated else { return }
        let inFlight = Set(s.outstandingFileTransfers.map { $0.file.fileURL.lastPathComponent })
        let courses = (try? FileManager.default.contentsOfDirectory(
            at: UserContent.coursesDir, includingPropertiesForKeys: nil)) ?? []
        for f in courses where f.pathExtension == "json" && !inFlight.contains(f.lastPathComponent) {
            s.transferFile(f, metadata: ["kind": "course"])
        }
        let images = (try? FileManager.default.contentsOfDirectory(
            at: UserContent.holemapsDir, includingPropertiesForKeys: nil)) ?? []
        for f in images where !inFlight.contains(f.lastPathComponent) && f.lastPathComponent.first != "." {
            s.transferFile(f, metadata: ["kind": "holemap"])
        }
    }
    #endif
}
#endif
