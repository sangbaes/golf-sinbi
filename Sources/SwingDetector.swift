#if os(watchOS)
import Foundation
import CoreMotion
import CoreLocation
import HealthKit
import WatchKit
import simd

/// 감지된 스윙 1회의 템포 기록.
struct SwingRecord: Identifiable {
    let id = UUID()
    let date: Date
    let backswing: TimeInterval   // 테이크어웨이(임계 통과)→탑
    let downswing: TimeInterval   // 탑→임팩트
    let peakAccelG: Double        // 임팩트 피크 가속도(g)
    let planeShiftDeg: Double?    // 백스윙 대비 다운스윙 평면 각도 차(°, 부호는 방향)
    let backPlaneDevDeg: Double?  // 백스윙 평면 이탈(가중 RMS, °)
    let downPlaneDevDeg: Double?  // 다운스윙 평면 이탈(°)
    let backLiftDeg: Double?      // 백스윙 들림(후반 기울기 − 전반, °. + = 들림)
    let downArcM: Double?         // 다운스윙 아크 반경(m)
    let followArcM: Double?       // 팔로우스루 아크 반경(m) — 다운보다 줄면 팔 접힘
    let basic: Bool               // 기본 센서(100Hz) 감지 — 임팩트 g·궤도·아크는 비움

    var ratio: Double { backswing / max(downswing, 0.01) }
}

/// 한 스윙의 궤도(평면·아크) 측정값 묶음.
struct PlaneMetrics {
    var shiftDeg: Double?      // 백스윙↔다운스윙 지배축 각도 차(기존 지표, 호환 유지)
    var backDevDeg: Double?    // 백스윙 평면 이탈
    var downDevDeg: Double?    // 다운스윙 평면 이탈
    var backLiftDeg: Double?   // 백스윙 들림
    var downArcM: Double?      // 다운스윙 아크 반경(m) — r = a_c/ω² 추정
    var followArcM: Double?    // 팔로우스루 아크 반경(m) — 다운 대비 줄면 팔이 접힌 것
}

/// Core Motion 으로 골프 스윙을 감지하고 템포(백스윙:다운스윙)를 계산한다.
/// HKWorkoutSession(골프) 으로 손목이 내려가거나 화면이 꺼져도 수집이 유지된다.
///
/// 센서 경로 2가지:
/// - 고주파(Series 8+/워치 12): CMBatchedSensorManager — 200Hz 디바이스모션으로 상태머신을
///   돌리고, 800Hz·±256g 가속도 스트림으로 임팩트 피크(g)와 임팩트 시각을 정밀 측정.
///   일반 가속도계는 ~16g 에서 포화되므로 풀스윙 임팩트 강도는 이 경로에서만 유효하다.
/// - 폴백(800Hz 미지원 구형 워치 · 스트림 오류): CMMotionManager 100Hz 로 **스윙 감지만**.
///   샷 위치·시각·템포는 기록하지만, 포화·저해상도로 믿기 어려운 임팩트 g·궤도·아크는 비운다
///   (ShotRecord.basicSensor = true).
///
/// 상태머신: 정지(어드레스) → 백스윙(각속도 상승·회전 누적) → 탑(각속도 급감)
///           → 다운스윙 → 임팩트(가속도 피크) → 쿨다운
final class SwingSessionManager: NSObject, ObservableObject, HKWorkoutSessionDelegate {

    @Published var running = false
    @Published var statusText = "정지"
    @Published var swings: [SwingRecord] = []
    @Published var lastSwing: SwingRecord?
    @Published var errorText: String?
    /// 800Hz 고주파 센서 경로가 활성인지(UI 표시용).
    @Published var highRate = false
    /// 기본 센서(100Hz) 폴백으로 동작 중인지 — 스윙 감지·위치·템포만(UI 표시용).
    @Published var basicMode = false
    /// 연습 모드: 스윙 직후 구질 라벨 버튼을 띄운다. 꺼져 있으면(필드) 기록만 한다.
    @Published var practiceMode: Bool = UserDefaults.standard.bool(forKey: "practiceMode") {
        didSet { UserDefaults.standard.set(practiceMode, forKey: "practiceMode") }
    }

    /// 선택 중인 클럽 — 이후 감지되는 샷마다 기록된다(세션 도중 변경 가능, 마지막 값 유지).
    @Published var club: ClubType = ClubType(rawValue: UserDefaults.standard.string(forKey: "club") ?? "") ?? .iron {
        didSet { UserDefaults.standard.set(club.rawValue, forKey: "club") }
    }

    /// 진행 중인 라운드 로그(스윙마다 위치 스냅샷이 append 된다). 정지 시 nil.
    @Published private(set) var currentRound: RoundLog?

    /// 스윙 순간의 현재 위치를 제공한다(뷰에서 LocationManager 를 연결). 없으면 위치 없이 기록.
    var locationProvider: (() -> CLLocation?)?

    /// 라운드 모드에서 현재 플레이 중인 홀 번호(뷰가 홀 전환 시 메인에서 갱신).
    /// 샷 확정 시 메인 스레드에서 읽어 ShotRecord 에 기록한다. 연습장 등은 nil.
    var currentHoleNumber: Int?

    /// 라운드에 붙일 코스명(선택). start 전에 설정.
    var courseName: String?

    /// 라운드 로그 저장 IO 전용 백그라운드 큐(모션/메인 스레드 방해 방지).
    private let ioQueue = DispatchQueue(label: "roundlog.io", qos: .utility)

    // MARK: - 감지 파라미터 (필드 튜닝 대상 — 라운드/연습장 데이터로 조정)
    private let quietRot = 0.6          // rad/s: 이하면 정지(어드레스)로 간주
    private let quietDuration = 0.3     // s: 스윙 시작 전 요구되는 정지 시간
    private let quietGrace = 0.6        // s: 정지 충족 후 이 시간 안에 시작해야 인정
    private let startRot = 1.8          // rad/s: 백스윙 시작 판정 각속도
    private let minPeakRot = 2.5        // rad/s: 백스윙 중 최소 피크 각속도
    private let topRot = 0.9            // rad/s: 이 아래로 떨어지면 탑(전환점)
    private let minAccumAngle = 1.2     // rad: 백스윙 최소 누적 회전각
    private let impactMinAcc = 3.5      // g: 임팩트 최소 피크 가속도
    private let backswingRange = 0.35...1.8   // s
    private let downswingRange = 0.12...0.65  // s
    private let cooldown = 2.0          // s: 임팩트 후 대기(팔로스루/리커버리 무시)
    private let accelWindowTail = 0.08  // s: 임팩트 뒤로 피크 탐색을 허용하는 여유
    private let pendingTimeout = 2.0    // s: 800Hz 배치가 안 오면 폴백 값으로 마감

    // MARK: - 내부 상태
    /// 상태머신·링버퍼 접근은 전부 이 직렬 큐에서만 한다(배치/폴백 콜백 공통).
    private let motionQueue = DispatchQueue(label: "swing.motion", qos: .userInteractive)
    private let motion = CMMotionManager()           // 폴백 경로
    private let legacyQueue = OperationQueue()
    private var batched: CMBatchedSensorManager?     // 고주파 경로
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var motionStarted = false                // main 에서만 접근

    private enum Phase { case idle, backswing, downswing }
    private var phase = Phase.idle
    private var quietSince: TimeInterval?
    private var quietSatisfiedUntil: TimeInterval = -1
    private var lastT: TimeInterval?
    private var tStart: TimeInterval = 0
    private var tTop: TimeInterval = 0
    private var accumAngle = 0.0
    private var peakRot = 0.0
    private var peakAcc = 0.0
    private var tPeakAcc: TimeInterval = 0
    private var lastImpact: TimeInterval = -10

    // 스윙 궤도(plane) 측정 상태 (motionQueue 전용)
    // 각속도 벡터를 attitude 로 기준(지면) 좌표계로 돌려 샘플(ω·dt)로 모은다.
    // 지배축·평면 이탈·백스윙 들림을 모두 이 샘플에서 계산한다. (~1초 × 100Hz ≈ 100개)
    private var backSamples: [SIMD3<Double>] = []  // 백스윙 구간 ω_ref·dt
    private var downSamples: [SIMD3<Double>] = []  // 다운스윙 구간 ω_ref·dt

    // 스윙 아크(반경) 측정 상태 (motionQueue 전용)
    // 원운동 근사: r = |userAcc|·9.81 / |ω|² (임팩트 근방은 접선가속도 ≈ 0 이라 |a| ≈ 구심).
    private var downArcSamples: [(a: Double, w: Double)] = []    // 다운스윙 (가속도 g, 각속도 rad/s)
    private var followArcSamples: [(a: Double, w: Double)] = []  // 임팩트 후 팔로우스루
    private var followUntil: TimeInterval = -1                   // 팔로우 수집 종료 시각
    private let followWindow: TimeInterval = 0.35                // s: 임팩트 후 수집 구간
    /// CMRotationMatrix 의 dev→ref 곱 방향(문서가 모호) — 스윙 시작 시 중력으로 판별.
    private var attitudeNeedsTranspose = false

    // 고주파 경로 상태 (motionQueue 전용)
    private var usingBatched = false
    /// 최근 ~3초의 800Hz 가속도 샘플(크기, g). 중력 포함 원시값이지만 임팩트 피크(수십 g)
    /// 대비 ~1g 는 무시 가능.
    private struct AccelSample { let t: TimeInterval; let g: Double }
    private var accelRing: [AccelSample] = []
    /// 디바이스모션이 임팩트를 판정했지만 800Hz 배치(지연 도착)를 기다리는 스윙.
    private struct PendingSwing {
        let tStart: TimeInterval
        let tTop: TimeInterval
        let impactT: TimeInterval     // 디바이스모션 기준(폴백)
        let fallbackPeak: Double      // userAcceleration 피크(포화 가능)
        let metrics: PlaneMetrics     // 궤도(평면) 측정값
    }
    private var pendingSwing: PendingSwing?

    // MARK: - 세션 제어

    func start() {
        guard !running else { return }
        errorText = nil
        store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: []) { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                guard ok else { self.errorText = "HealthKit 권한이 필요합니다."; return }
                self.beginWorkout()
            }
        }
    }

    private func beginWorkout() {
        let cfg = HKWorkoutConfiguration()
        cfg.activityType = .golf
        cfg.locationType = .outdoor
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: cfg)
            s.delegate = self
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: cfg)
            session = s
            builder = b
            s.startActivity(with: Date())
            b.beginCollection(withStart: Date()) { _, _ in }
            // 새 라운드 시작: 이후 감지되는 스윙마다 위치와 함께 이 로그에 쌓인다.
            let round = RoundLog(startedAt: Date(), courseName: courseName)
            currentRound = round
            persist(round)
            running = true
            // 고주파 배치 센서는 워크아웃 세션이 .running 이 된 뒤에만 시작 가능 →
            // 델리게이트 콜백(didChangeTo .running)에서 startMotionIfNeeded 를 부른다.
            setStatus("센서 준비…")
        } catch {
            errorText = "세션 시작 실패: \(error.localizedDescription)"
        }
    }

    func stop() {
        stopBatchedMotion()
        motion.stopDeviceMotionUpdates()
        motionQueue.async { [weak self] in
            guard let self else { return }
            self.pendingSwing = nil      // 정지 직전의 미확정 스윙은 버린다
            self.accelRing.removeAll()
            self.usingBatched = false
            self.phase = .idle
            self.quietSince = nil
            self.lastT = nil
        }
        session?.end()
        builder?.discardWorkout()   // 프로토타입: 건강앱에 운동 기록을 남기지 않음
        session = nil
        builder = nil
        motionStarted = false
        running = false
        highRate = false
        basicMode = false
        setStatus("정지")
        // 세션 종료 = 동기화 타이밍: 기록된 라운드를 폰 전송 큐에 올린다.
        SyncManager.shared.syncAll()
    }

    // MARK: - 모션 파이프라인 시작/전환

    /// 워크아웃 세션이 .running 이 되면 호출된다(main). 고주파 → 실패 시 폴백.
    private func startMotionIfNeeded() {
        guard running, !motionStarted else { return }
        motionStarted = true
        if !startBatchedMotion() { startLegacyMotion() }
        setStatus("스윙 대기")
    }

    /// CMBatchedSensorManager 경로. 지원 기기가 아니면 false.
    private func startBatchedMotion() -> Bool {
        guard CMBatchedSensorManager.isDeviceMotionSupported,
              CMBatchedSensorManager.isAccelerometerSupported else { return false }
        let mgr = CMBatchedSensorManager()
        batched = mgr
        motionQueue.async { [weak self] in self?.usingBatched = true }
        highRate = true

        // 200Hz 디바이스모션 → 상태머신(기존 100Hz 와 동일 로직, 해상도 2배)
        mgr.startDeviceMotionUpdates { [weak self] batch, error in
            guard let self else { return }
            if error != nil { self.handleBatchedFailure(); return }
            guard let batch else { return }
            self.motionQueue.async { for dm in batch { self.process(dm) } }
        }
        // 800Hz 가속도(±256g) → 링버퍼. 임팩트 피크/시각 정밀 측정에 사용.
        mgr.startAccelerometerUpdates { [weak self] batch, error in
            guard let self else { return }
            if error != nil { self.handleBatchedFailure(); return }
            guard let batch else { return }
            self.motionQueue.async { self.ingest(accelBatch: batch) }
        }
        return true
    }

    private func stopBatchedMotion() {
        batched?.stopDeviceMotionUpdates()
        batched?.stopAccelerometerUpdates()
        batched = nil
    }

    /// 고주파 스트림 오류 시 1회만 폴백 경로로 전환한다.
    private func handleBatchedFailure() {
        motionQueue.async { [weak self] in
            guard let self, self.usingBatched else { return }
            self.usingBatched = false
            // 미확정 스윙은 디바이스모션 값으로 마감
            if let p = self.pendingSwing {
                self.publishSwing(tStart: p.tStart, tTop: p.tTop,
                                  impactT: p.impactT, peakG: p.fallbackPeak,
                                  metrics: self.enrichedWithArc(p.metrics))
                self.pendingSwing = nil
                self.followUntil = -1
            }
            self.accelRing.removeAll()
            DispatchQueue.main.async {
                self.stopBatchedMotion()
                self.highRate = false
                if self.running { self.startLegacyMotion() }
            }
        }
    }

    /// CMMotionManager 100Hz 폴백(기존 경로).
    private func startLegacyMotion() {
        guard motion.isDeviceMotionAvailable else {
            DispatchQueue.main.async { self.errorText = "모션 센서를 사용할 수 없습니다." }
            return
        }
        DispatchQueue.main.async { self.basicMode = true }
        motion.deviceMotionUpdateInterval = 1.0 / 100.0
        legacyQueue.maxConcurrentOperationCount = 1
        motion.startDeviceMotionUpdates(to: legacyQueue) { [weak self] dm, _ in
            guard let self, let dm else { return }
            self.motionQueue.async { self.process(dm) }
        }
    }

    // MARK: - 상태머신 (motionQueue 전용)

    private func process(_ dm: CMDeviceMotion) {
        let t = dm.timestamp
        let r = dm.rotationRate
        let a = dm.userAcceleration
        let rot = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
        let acc = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        let dt = lastT.map { min(max(t - $0, 0), 0.05) } ?? 0.01
        lastT = t

        // 팔로우스루 아크 수집(임팩트 직후 followWindow 동안) — 끝나면 스윙 확정 시도
        if followUntil > 0 {
            if t < followUntil {
                followArcSamples.append((a: acc, w: rot))
            } else {
                followUntil = -1
                finalizePendingIfReady()
            }
        }

        // 800Hz 배치가 오래 안 오면(스트림 지연) 미확정 스윙을 폴백 값으로 마감
        if let p = pendingSwing, t - p.impactT > pendingTimeout {
            publishSwing(tStart: p.tStart, tTop: p.tTop, impactT: p.impactT,
                         peakG: p.fallbackPeak, metrics: enrichedWithArc(p.metrics))
            pendingSwing = nil
            followUntil = -1
        }

        if t - lastImpact < cooldown { return }

        switch phase {
        case .idle:
            if rot < quietRot {
                if quietSince == nil { quietSince = t }
                if t - (quietSince ?? t) >= quietDuration { quietSatisfiedUntil = t }
            } else {
                quietSince = nil
                // 어드레스 정지 직후의 모션 개시만 백스윙으로 인정 (걷기 등 오탐 억제)
                if rot > startRot, t - quietSatisfiedUntil < quietGrace {
                    phase = .backswing
                    tStart = t
                    accumAngle = 0
                    peakRot = rot
                    beginPlaneTracking(dm)
                    setStatus("백스윙…")
                }
            }

        case .backswing:
            accumAngle += rot * dt
            peakRot = max(peakRot, rot)
            backSamples.append(rotationInRef(dm) * dt)
            if t - tStart > backswingRange.upperBound + 0.4 {
                resetToIdle()   // 백스윙이 너무 김 → 스윙 아님
            } else if peakRot > minPeakRot, accumAngle > minAccumAngle, rot < topRot {
                phase = .downswing
                tTop = t
                peakAcc = 0
                tPeakAcc = t
                setStatus("다운스윙…")
            }

        case .downswing:
            if acc > peakAcc { peakAcc = acc; tPeakAcc = t }
            downSamples.append(rotationInRef(dm) * dt)
            downArcSamples.append((a: acc, w: rot))
            if t - tTop > downswingRange.upperBound + 0.2 {
                resetToIdle()   // 임팩트 없음(중단/빈스윙 흉내 등)
            } else if peakAcc >= impactMinAcc, acc < peakAcc * 0.5, t - tPeakAcc > 0.03 {
                lastImpact = t
                let p = PendingSwing(tStart: tStart, tTop: tTop,
                                     impactT: tPeakAcc, fallbackPeak: peakAcc,
                                     metrics: computePlaneMetrics())
                resetToIdle()
                // 팔로우스루 아크 수집을 시작하고, 수집이 끝난 뒤 발행한다
                // (800Hz 배치 경로는 배치 도착도 함께 대기).
                followArcSamples.removeAll(keepingCapacity: true)
                followUntil = t + followWindow
                pendingSwing = p
            }
        }
    }

    // MARK: - 800Hz 가속도 링버퍼 (motionQueue 전용)

    private func ingest(accelBatch: [CMAccelerometerData]) {
        guard !accelBatch.isEmpty else { return }
        for d in accelBatch {
            let a = d.acceleration
            let g = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            accelRing.append(AccelSample(t: d.timestamp, g: g))
        }
        // 최근 3초만 유지 (800Hz ≈ 2400 샘플)
        if let latest = accelRing.last?.t,
           let cut = accelRing.firstIndex(where: { $0.t > latest - 3.0 }), cut > 0 {
            accelRing.removeFirst(cut)
        }
        finalizePendingIfReady()
    }

    /// 팔로우스루 수집이 끝났고(필수), 배치 경로면 임팩트 구간 800Hz 데이터도 도착했으면
    /// 스윙을 확정 발행한다. 안전망은 process() 상단의 pendingTimeout.
    private func finalizePendingIfReady() {
        guard let p = pendingSwing else { return }
        guard followUntil < 0 else { return }   // 팔로우 아크 수집 중
        let metrics = enrichedWithArc(p.metrics)

        if usingBatched {
            guard let latest = accelRing.last?.t else { return }
            let windowEnd = p.impactT + accelWindowTail
            guard latest >= windowEnd else { return }
            let window = accelRing.filter { $0.t >= p.tTop && $0.t <= windowEnd }
            if let peak = window.max(by: { $0.g < $1.g }) {
                // 임팩트 시각도 800Hz 피크 시점으로 정밀화(다운스윙 시간 해상도 1.25ms)
                publishSwing(tStart: p.tStart, tTop: p.tTop, impactT: peak.t,
                             peakG: peak.g, metrics: metrics)
            } else {
                publishSwing(tStart: p.tStart, tTop: p.tTop, impactT: p.impactT,
                             peakG: p.fallbackPeak, metrics: metrics)
            }
        } else {
            publishSwing(tStart: p.tStart, tTop: p.tTop, impactT: p.impactT,
                         peakG: p.fallbackPeak, metrics: metrics)
        }
        pendingSwing = nil
    }

    /// 아크 반경 지표를 채워 넣는다(확정 시점에 호출).
    private func enrichedWithArc(_ m: PlaneMetrics) -> PlaneMetrics {
        var m = m
        m.downArcM = arcRadius(downArcSamples)
        m.followArcM = arcRadius(followArcSamples)
        return m
    }

    /// 아크 반경 추정(m): r = |a|·9.81/ω². 속도가 충분한 샘플만 쓰고 중앙값으로 잡음 억제.
    /// 손목 기준 반경이라 절대값보다 "다운 vs 팔로우" 비교·추세가 의미 있다.
    private func arcRadius(_ samples: [(a: Double, w: Double)]) -> Double? {
        let rs = samples.compactMap { s -> Double? in
            guard s.w > 3.0, s.a > 0.5 else { return nil }
            let r = s.a * 9.81 / (s.w * s.w)
            return (0.1...2.5).contains(r) ? r : nil
        }
        guard rs.count >= 5 else { return nil }
        return rs.sorted()[rs.count / 2]
    }

    // MARK: - 스윙 궤도(plane shift) 계산 (motionQueue 전용)

    /// 백스윙 시작 시 호출: 샘플 초기화 + attitude 행렬의 곱 방향을 중력으로 판별.
    /// v_ref = R·v_dev 가 맞다면 R·gravity_dev ≈ (0,0,-1) 이어야 한다.
    private func beginPlaneTracking(_ dm: CMDeviceMotion) {
        backSamples.removeAll(keepingCapacity: true)
        downSamples.removeAll(keepingCapacity: true)
        downArcSamples.removeAll(keepingCapacity: true)
        let m = dm.attitude.rotationMatrix
        let g = dm.gravity
        let zDirect = m.m31 * g.x + m.m32 * g.y + m.m33 * g.z   // (R·g).z
        let zTrans  = m.m13 * g.x + m.m23 * g.y + m.m33 * g.z   // (Rᵀ·g).z
        attitudeNeedsTranspose = zTrans < zDirect   // -1 에 더 가까운 쪽이 dev→ref
    }

    /// 각속도 벡터를 기준(지면) 좌표계로 변환한다.
    private func rotationInRef(_ dm: CMDeviceMotion) -> SIMD3<Double> {
        let r = dm.rotationRate
        let m = dm.attitude.rotationMatrix
        if attitudeNeedsTranspose {
            return SIMD3(m.m11 * r.x + m.m21 * r.y + m.m31 * r.z,
                         m.m12 * r.x + m.m22 * r.y + m.m32 * r.z,
                         m.m13 * r.x + m.m23 * r.y + m.m33 * r.z)
        } else {
            return SIMD3(m.m11 * r.x + m.m12 * r.y + m.m13 * r.z,
                         m.m21 * r.x + m.m22 * r.y + m.m23 * r.z,
                         m.m31 * r.x + m.m32 * r.y + m.m33 * r.z)
        }
    }

    /// 한 스윙의 궤도 지표 일괄 계산(임팩트 확정 시점, motionQueue).
    private func computePlaneMetrics() -> PlaneMetrics {
        PlaneMetrics(shiftDeg: computePlaneShift(),
                     backDevDeg: planarityDev(backSamples),
                     downDevDeg: planarityDev(downSamples),
                     backLiftDeg: computeBackLift())
    }

    /// 백스윙/다운스윙 지배 회전축 사이의 평면 각도 차(°) — 기존 지표(호환 유지).
    /// 다운스윙은 역방향 회전이므로 백스윙 축을 반전해 비교 — 온플레인이면 0° 근처.
    private func computePlaneShift() -> Double? {
        guard let bAxis = dominantAxis(backSamples), let dAxis = dominantAxis(downSamples) else { return nil }
        let b = -bAxis
        let d = dAxis
        let dot = max(-1.0, min(1.0, simd_dot(b, d)))
        var deg = acos(dot) * 180.0 / .pi
        if simd_dot(simd_cross(b, d), SIMD3<Double>(0, 0, 1)) < 0 { deg = -deg }
        return deg
    }

    /// 샘플 합(회전량 가중)의 단위 지배축. 회전이 거의 없으면 nil.
    private func dominantAxis(_ samples: [SIMD3<Double>]) -> SIMD3<Double>? {
        let sum = samples.reduce(SIMD3<Double>.zero, +)
        guard simd_length(sum) > 1e-6 else { return nil }
        return simd_normalize(sum)
    }

    /// 구간 평면 이탈(°): 순간 회전축들이 지배축에서 벗어난 각도의 회전량 가중 RMS.
    /// 온플레인 스윙은 축이 한 방향으로 유지돼 값이 작고, 궤도가 흔들리면 커진다.
    private func planarityDev(_ samples: [SIMD3<Double>]) -> Double? {
        guard samples.count >= 5, let n = dominantAxis(samples) else { return nil }
        var acc = 0.0, wSum = 0.0
        for v in samples {
            let w = simd_length(v)
            guard w > 1e-9 else { continue }
            let d = max(-1.0, min(1.0, simd_dot(v / w, n)))
            let ang = acos(d)
            acc += w * ang * ang
            wSum += w
        }
        guard wSum > 1e-9 else { return nil }
        return (acc / wSum).squareRoot() * 180.0 / .pi
    }

    /// 평면 기울기(°): 평면 법선(회전축)의 수직 성분으로 계산.
    /// 0° = 수평 스윙(야구), 90° = 수직 스윙. 커질수록 가파른(업라이트) 평면.
    private func inclineDeg(_ axis: SIMD3<Double>) -> Double {
        acos(min(1.0, abs(axis.z))) * 180.0 / .pi
    }

    /// 백스윙 들림(°): 회전량 기준 전반부 평면 대비 후반부(탑 직전) 평면이
    /// 얼마나 가파라졌는지. + = 탑으로 가며 들어올려짐(투어프로 피드백의 슬라이스 원인).
    private func computeBackLift() -> Double? {
        let samples = backSamples
        guard samples.count >= 8 else { return nil }
        let weights = samples.map(simd_length)
        let total = weights.reduce(0, +)
        guard total > 1e-6 else { return nil }
        var cum = 0.0
        var split = samples.count / 2
        for (i, w) in weights.enumerated() {
            cum += w
            if cum >= total / 2 { split = i + 1; break }
        }
        guard split >= 3, samples.count - split >= 3,
              let n1 = dominantAxis(Array(samples[..<split])),
              let n2 = dominantAxis(Array(samples[split...])) else { return nil }
        return inclineDeg(n2) - inclineDeg(n1)
    }

    // MARK: - 스윙 확정/기록 (motionQueue 전용)

    private func publishSwing(tStart: TimeInterval, tTop: TimeInterval,
                              impactT: TimeInterval, peakG: Double, metrics rawMetrics: PlaneMetrics) {
        let back = tTop - tStart
        let down = impactT - tTop
        guard backswingRange.contains(back), downswingRange.contains(down) else { return }
        // 기본 센서(100Hz) 경로: 감지·템포만 남기고 임팩트 g·궤도·아크는 비운다.
        let basic = !usingBatched
        let metrics = basic ? PlaneMetrics() : rawMetrics
        let rec = SwingRecord(date: Date(), backswing: back, downswing: down,
                              peakAccelG: peakG, planeShiftDeg: metrics.shiftDeg,
                              backPlaneDevDeg: metrics.backDevDeg,
                              downPlaneDevDeg: metrics.downDevDeg,
                              backLiftDeg: metrics.backLiftDeg,
                              downArcM: metrics.downArcM,
                              followArcM: metrics.followArcM,
                              basic: basic)
        // 실제 임팩트 시각: 모션 타임스탬프(부팅 후 경과)를 실시각으로 역산.
        // 배치 전달 지연이 있어도 정확하다 — 스윙 캠 클립의 기준점.
        let impactDate = Date(timeIntervalSinceNow: impactT - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.async {
            // 위치·홀 번호 스냅샷은 메인에서 읽는다(뷰 상태 접근 안전).
            let shot = ShotRecord(date: rec.date,
                                  backswing: back,
                                  downswing: down,
                                  peakAccelG: peakG,
                                  planeShiftDeg: metrics.shiftDeg,
                                  backPlaneDevDeg: metrics.backDevDeg,
                                  downPlaneDevDeg: metrics.downDevDeg,
                                  backLiftDeg: metrics.backLiftDeg,
                                  downArcM: metrics.downArcM,
                                  followArcM: metrics.followArcM,
                                  club: self.club,
                                  holeNumber: self.currentHoleNumber,
                                  basicSensor: basic ? true : nil,
                                  location: self.locationProvider?())
            self.lastSwing = rec
            self.swings.insert(rec, at: 0)
            if self.swings.count > 50 { self.swings.removeLast() }
            self.currentRound?.shots.append(shot)
            if let round = self.currentRound { self.persist(round) }
            // 폰 스윙 캠에 즉시 알림 → 롤링 버퍼에서 이 샷의 클립을 잘라낸다.
            SyncManager.shared.sendSwingTrigger(shotID: shot.id, impact: impactDate, club: self.club)
            self.statusText = "스윙 대기"
            WKInterfaceDevice.current().play(.success)
        }
    }

    /// 연습 모드: 마지막 샷에 구질 라벨을 붙인다(main 에서 호출).
    func labelLastShot(_ shape: ShotShape) {
        guard var round = currentRound, !round.shots.isEmpty else { return }
        round.shots[round.shots.count - 1].shape = shape
        currentRound = round
        persist(round)
        WKInterfaceDevice.current().play(.click)
    }

    /// 라운드 로그를 백그라운드 큐에서 원자적으로 저장한다.
    private func persist(_ round: RoundLog) {
        ioQueue.async { RoundStorage.save(round) }
    }

    private func resetToIdle() {
        phase = .idle
        quietSince = nil
        if running { setStatus("스윙 대기") }
    }

    private func setStatus(_ s: String) {
        DispatchQueue.main.async { self.statusText = s }
    }

    // MARK: - HKWorkoutSessionDelegate

    func workoutSession(_ workoutSession: HKWorkoutSession,
                        didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        // 배치 센서는 세션이 실제로 돌기 시작한 뒤에만 시작할 수 있다.
        guard toState == .running else { return }
        DispatchQueue.main.async { self.startMotionIfNeeded() }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.errorText = "세션 오류: \(error.localizedDescription)" }
    }
}
#endif
