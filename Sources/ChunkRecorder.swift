#if os(iOS)
import Foundation
import AVFoundation
import UIKit

/// 롤링 버퍼 녹화기 — 카메라 영상을 10초 단위 청크 파일로 끊어서 쓰고,
/// 오래된 청크는 지운다. 청크 교체는 프레임 경계에서 일어나므로 끊김이 없다.
/// 저장공간 사용은 항상 최근 ~1분 분량(수십 MB)뿐이다.
final class ChunkRecorder: NSObject,
                           AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCaptureAudioDataOutputSampleBufferDelegate {

    struct Chunk {
        let url: URL
        let startDate: Date       // 첫 비디오 프레임의 실제 시각
        var endDate: Date?        // 마지막 프레임 시각(닫힐 때 확정)
        var closed = false        // finishWriting 완료 여부
    }

    let session = AVCaptureSession()
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    /// 캡처 콜백·라이터·청크 상태 전용 직렬 큐.
    private let queue = DispatchQueue(label: "swingcam.capture")

    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var sessionStarted = false
    private var chunkIndex = 0
    private var currentStartDate = Date()
    private var lastFrameDate = Date()
    private var rotateRequested = false

    /// queue 에서만 접근. 스냅샷은 chunksSnapshot() 으로.
    private var chunks: [Chunk] = []

    /// 청크가 닫힐 때마다 queue 에서 호출 — 컨트롤러가 클립 조립 시도용으로 쓴다.
    var onChunkClosed: (() -> Void)?

    /// 캡처 클록(systemUptime 계열) → 실제 시각 변환 오프셋.
    private var clockOffset: TimeInterval = 0

    private let chunkDuration: TimeInterval = 10
    private let retention: TimeInterval = 75   // 이보다 오래된 닫힌 청크는 삭제

    private static var chunksDir: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("swingcam-chunks", isDirectory: true)
    }

    // MARK: - 수명주기

    /// 카메라/마이크 권한을 요청하고 캡처를 시작한다. 완료는 메인에서 콜백.
    func start(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { videoOK in
            guard videoOK else { DispatchQueue.main.async { completion(false) }; return }
            // 마이크는 거부돼도 영상만으로 진행한다.
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                self.queue.async {
                    let ok = self.configureAndRun()
                    DispatchQueue.main.async { completion(ok) }
                }
            }
        }
    }

    private func configureAndRun() -> Bool {
        // 청크 폴더 초기화
        try? FileManager.default.removeItem(at: Self.chunksDir)
        try? FileManager.default.createDirectory(at: Self.chunksDir, withIntermediateDirectories: true)
        chunks = []
        chunkIndex = 0

        if session.inputs.isEmpty {
            session.beginConfiguration()
            session.sessionPreset = .hd1280x720
            guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let camIn = try? AVCaptureDeviceInput(device: cam),
                  session.canAddInput(camIn) else {
                session.commitConfiguration()
                return false
            }
            session.addInput(camIn)
            if let mic = AVCaptureDevice.default(for: .audio),
               let micIn = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(micIn) {
                session.addInput(micIn)
            }
            videoOut.setSampleBufferDelegate(self, queue: queue)
            audioOut.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
            if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
            session.commitConfiguration()
        }
        applyRotation()
        session.startRunning()
        return session.isRunning
    }

    /// 녹화 시작 시점의 거치 방향에 맞춰 프레임을 똑바로 세운다.
    /// 가로 거치(삼각대)로 찍으면 기존 세로 고정값(90°) 때문에 영상이 누워 저장되어
    /// 시뮬 화면 OCR 이 실패했다. RotationCoordinator 가 중력 기준 각도를 준다.
    private var rotationCoordinator: AnyObject?
    private func applyRotation() {
        guard let conn = videoOut.connection(with: .video) else { return }
        if #available(iOS 17.0, *) {
            var angle: CGFloat = 90
            if let camIn = session.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device })
                .first(where: { $0.hasMediaType(.video) }) {
                let rc = AVCaptureDevice.RotationCoordinator(device: camIn, previewLayer: nil)
                rotationCoordinator = rc
                angle = rc.videoRotationAngleForHorizonLevelCapture
            }
            if conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
        } else if conn.isVideoOrientationSupported {
            conn.videoOrientation = .portrait
        }
    }

    /// 녹화 종료 — 진행 중 청크를 닫고 캡처를 멈춘다.
    func stop() {
        queue.async {
            self.closeCurrentWriter()
            self.session.stopRunning()
        }
    }

    /// 다음 비디오 프레임에서 청크를 강제 교체한다(클립 구간을 빨리 닫기 위해).
    func forceRotate() {
        queue.async { self.rotateRequested = true }
    }

    /// 현재 청크 목록 스냅샷(동기). 조립 판단용.
    func chunksSnapshot() -> [Chunk] {
        queue.sync { chunks }
    }

    // MARK: - 캡처 콜백 (queue)

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if output === videoOut {
            // 캡처 클록 → 실제 시각 매핑 (호출 시점마다 갱신해도 드리프트 무시 가능)
            let clock: CMClock = session.synchronizationClock ?? CMClockGetHostTimeClock()
            clockOffset = Date().timeIntervalSince1970 - CMClockGetTime(clock).seconds
            let frameDate = Date(timeIntervalSince1970: clockOffset + pts.seconds)

            let needRotate = writer != nil &&
                (frameDate.timeIntervalSince(currentStartDate) >= chunkDuration || rotateRequested)
            if needRotate { closeCurrentWriter() }

            if writer == nil { startNewChunk(firstPTS: pts, firstDate: frameDate) }
            guard let videoIn, sessionStarted, videoIn.isReadyForMoreMediaData else { return }
            videoIn.append(sampleBuffer)
            lastFrameDate = frameDate
        } else if output === audioOut {
            guard let audioIn, sessionStarted, audioIn.isReadyForMoreMediaData else { return }
            audioIn.append(sampleBuffer)
        }
    }

    // MARK: - 청크 쓰기 (queue)

    private func startNewChunk(firstPTS: CMTime, firstDate: Date) {
        rotateRequested = false
        chunkIndex += 1
        let url = Self.chunksDir.appendingPathComponent("chunk_\(chunkIndex).mov")
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }

        let vSettings = videoOut.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = true
        if w.canAdd(vIn) { w.add(vIn) }

        let aSettings = audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
        aIn.expectsMediaDataInRealTime = true
        if w.canAdd(aIn) { w.add(aIn) }

        guard w.startWriting() else { return }
        w.startSession(atSourceTime: firstPTS)

        writer = w
        videoIn = vIn
        audioIn = aIn
        sessionStarted = true
        currentStartDate = firstDate
        lastFrameDate = firstDate
        chunks.append(Chunk(url: url, startDate: firstDate))
    }

    private func closeCurrentWriter() {
        guard let w = writer else { return }
        let url = w.outputURL
        let end = lastFrameDate
        videoIn?.markAsFinished()
        audioIn?.markAsFinished()
        writer = nil
        videoIn = nil
        audioIn = nil
        sessionStarted = false
        if let i = chunks.firstIndex(where: { $0.url == url }) { chunks[i].endDate = end }

        w.finishWriting { [weak self] in
            guard let self else { return }
            self.queue.async {
                if let i = self.chunks.firstIndex(where: { $0.url == url }) {
                    self.chunks[i].closed = true
                }
                self.pruneOldChunks()
                self.onChunkClosed?()
            }
        }
    }

    private func pruneOldChunks() {
        let cutoff = Date().addingTimeInterval(-retention)
        for c in chunks where c.closed && (c.endDate ?? .distantFuture) < cutoff {
            try? FileManager.default.removeItem(at: c.url)
        }
        chunks.removeAll { $0.closed && ($0.endDate ?? .distantFuture) < cutoff }
    }
}
#endif
