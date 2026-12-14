#if os(iOS)
import Foundation
import AVFoundation
import UIKit
import os

private let camLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "golfsinbi", category: "swingcam")

/// 현장 진단용 파일 로그 — Documents/swingcam.log 에 append (devicectl 로 뽑아 볼 수 있다).
enum CamFileLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("swingcam.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()
    /// 1MB 넘으면 비운다(세션 시작 시 호출).
    static func rotateIfLarge() {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if (size ?? 0) > 1_000_000 { try? FileManager.default.removeItem(at: url) }
    }

    static func log(_ msg: String) {
        let line = "\(fmt.string(from: Date())) \(msg)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.data(using: .utf8)!.write(to: url)
        }
    }
}

/// 스윙 캠 총괄 — 롤링 버퍼 녹화를 돌리다가 워치 스윙 트리거(또는 수동 버튼)가 오면
/// 임팩트 앞 3초 + 뒤 2초를 클립으로 저장한다. 클립 파일명 = 샷 UUID 라서
/// 라운드 기록이 동기화되면 샷 상세에서 바로 재생된다.
final class SwingCamController: ObservableObject {
    static let shared = SwingCamController()

    @Published var isRecording = false
    @Published var clipCount = 0          // 이번 세션에 저장된 클립 수
    @Published var statusText = ""
    @Published var lastClipURL: URL?

    let recorder = ChunkRecorder()

    private struct ClipJob {
        let shotID: UUID
        let impact: Date
        let preRoll: TimeInterval
        let postRoll: TimeInterval
        let created = Date()
        var from: Date { impact.addingTimeInterval(-preRoll) }
        var to: Date { impact.addingTimeInterval(postRoll) }
    }

    /// 메인 스레드에서만 접근.
    private var jobs: [ClipJob] = []
    private var assembling = Set<UUID>()

    private init() {
        recorder.onChunkClosed = { [weak self] in
            DispatchQueue.main.async { self?.tryAssemble() }
        }
    }

    // MARK: - 시작/종료

    func startSession() {
        guard !isRecording else { return }
        statusText = "카메라 준비 중…"
        CamFileLog.rotateIfLarge()
        recorder.start { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.statusText = "카메라를 열 수 없습니다. 설정에서 카메라 권한을 확인하세요."
                return
            }
            self.isRecording = true
            self.clipCount = 0
            self.statusText = "녹화 중 — 워치 스윙을 기다립니다"
            UIApplication.shared.isIdleTimerDisabled = true
            // 워치 스윙 트리거 연결
            SyncManager.shared.swingTrigger = { [weak self] shotID, impact, club in
                self?.enqueueClip(shotID: shotID, impact: impact, club: club)
            }
        }
    }

    func stopSession() {
        guard isRecording else { return }
        SyncManager.shared.swingTrigger = nil
        recorder.stop()
        isRecording = false
        statusText = clipCount > 0 ? "종료 — 클립 \(clipCount)개 저장됨" : "종료"
        UIApplication.shared.isIdleTimerDisabled = false
        // jobs 는 지우지 않는다 — 종료 직전 스윙의 클립도 마지막 청크가 닫히면 마저 조립된다.
    }

    // MARK: - 클립 작업

    /// 워치 스윙 트리거 수신(메인).
    /// 포스트롤은 클럽별 — 결과 패널 등장 실측(웨지 임팩트+9초, 아이언 +10초, 드라이버 +12초)에
    /// 여유를 더한 값. 클럽 정보가 없으면 가장 긴 드라이버 기준.
    func enqueueClip(shotID: UUID, impact: Date, club: ClubType? = nil) {
        let postRoll: TimeInterval
        switch club {
        case .wedge:          postRoll = 10.0
        case .iron, .utility: postRoll = 12.0
        default:              postRoll = 15.0   // driver, wood, 미상
        }
        guard isRecording else { return }
        let job = ClipJob(shotID: shotID, impact: impact, preRoll: 3.0, postRoll: postRoll)
        camLog.info("enqueue clip \(shotID): \(job.from) ~ \(job.to)")
        CamFileLog.log("enqueue \(shotID.uuidString.prefix(8)) window=\(job.from)~\(job.to)")
        jobs.append(job)
        statusText = "스윙 감지! 클립 준비 중…"
        // 포스트롤이 지나면 진행 중 청크를 강제로 닫아 바로 조립할 수 있게 한다.
        let wait = max(0.3, job.to.timeIntervalSinceNow + 0.3)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            self?.recorder.forceRotate()
        }
    }

    /// 수동 저장 — 버튼 누른 시점 기준 직전 5초. (워치 없이 테스트하거나 놓친 샷 보관용)
    func saveManualClip() {
        guard isRecording else { return }
        enqueueClip(shotID: UUID(), impact: Date().addingTimeInterval(-1.5))
    }

    /// 닫힌 청크로 덮을 수 있는 작업을 조립한다(청크가 닫힐 때마다 호출).
    private func tryAssemble() {
        guard !jobs.isEmpty else { return }
        let chunks = recorder.chunksSnapshot()
        for c in chunks {
            CamFileLog.log("chunk \(c.url.lastPathComponent): \(c.startDate)~\(c.endDate.map(String.init(describing:)) ?? "nil") closed=\(c.closed)")
        }
        // 오래 기다려도 조립이 안 되는 작업은 폐기(녹화 시작 전 구간 등)
        jobs.removeAll { $0.created.timeIntervalSinceNow < -60 }

        for job in jobs where !assembling.contains(job.shotID) {
            // 녹화 시작 직후의 스윙: 프리롤이 첫 청크보다 이르면 가능한 범위로 줄인다.
            var from = job.from
            if let first = chunks.first, first.startDate > from { from = first.startDate }
            guard ClipAssembler.ready(chunks: chunks, from: from, to: job.to) else {
                camLog.info("job \(job.shotID) not ready yet (\(from) ~ \(job.to))")
                CamFileLog.log("job \(job.shotID.uuidString.prefix(8)) NOT READY \(from)~\(job.to)")
                continue
            }

            camLog.info("assembling job \(job.shotID)")
            CamFileLog.log("assembling \(job.shotID.uuidString.prefix(8))")
            assembling.insert(job.shotID)
            let out = ClipStore.url(for: job.shotID)
            ClipAssembler.assemble(chunks: chunks, from: from, to: job.to, output: out) { [weak self] ok, reason in
                guard let self else { return }
                self.assembling.remove(job.shotID)
                self.jobs.removeAll { $0.shotID == job.shotID }
                CamFileLog.log(ok ? "SAVED \(out.lastPathComponent)" : "FAILED: \(reason ?? "?")")
                if ok {
                    camLog.info("clip saved: \(out.lastPathComponent)")
                    self.clipCount += 1
                    self.lastClipURL = out
                    self.statusText = self.isRecording
                        ? "클립 \(self.clipCount)개 저장 — 녹화 계속"
                        : "종료 — 클립 \(self.clipCount)개 저장됨"
                    // 시뮬 화면 자동 판독 — 비거리는 공이 멈춘 뒤라 마지막 프레임에서 읽는다.
                    Task.detached(priority: .utility) {
                        guard let sim = await SimReader.read(clipURL: out, shotID: job.shotID) else {
                            CamFileLog.log("sim OCR no data \(job.shotID.uuidString.prefix(8))")
                            return
                        }
                        SimStore.save(sim)
                        CamFileLog.log("sim OCR \(job.shotID.uuidString.prefix(8)): carry=\(sim.carryM.map { String($0) } ?? "?") raw=\(sim.raw)")
                        await MainActor.run {
                            if let c = sim.carryM, self.isRecording {
                                self.statusText = "클립 \(self.clipCount)개 · 비거리 \(String(format: "%.1f", c))m"
                            }
                        }
                    }
                } else {
                    camLog.error("clip FAILED: \(reason ?? "?")")
                    if self.isRecording {
                        self.statusText = "클립 저장 실패: \(reason ?? "원인 미상")"
                    }
                }
            }
        }
    }
}
#endif
