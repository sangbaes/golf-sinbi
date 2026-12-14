import SwiftUI
import CoreLocation
#if os(watchOS)
import WatchKit
#endif

/// 자동 진행 라운드 모드.
///
/// 흐름: 티 찾아가기(파랑) → 플레이(그린 거리, 초록) → 그린 접근(홀아웃) → 다음 홀 티 찾아가기 …
/// - 티 반경 30m 도착 → 그린 거리로 전환
/// - 그린 중앙 반경 30m 접근 → 다음 홀로 전환 (다음 티 좌표가 있으면 티 안내부터, 없으면 그린 거리)
/// - 스와이프로 언제든 수동 홀 이동, 티 안내 화면 탭 = 그린 거리로 즉시 전환
struct RoundView: View {
    let course: Course
    @ObservedObject var location: LocationManager

    enum Phase { case toTee, play }

    #if os(watchOS)
    /// 라운드 시작과 함께 스윙 감지·샷 기록을 켠다(운동 세션 포함).
    @StateObject private var swing = SwingSessionManager()
    #endif

    @State private var currentIndex = 0
    @State private var phase: Phase = .toTee
    /// 자동 전환으로 인덱스가 바뀔 때 onChange 의 phase 초기화를 건너뛰기 위한 플래그.
    @State private var suppressPhaseReset = false
    /// 시작 홀 선택(OUT/IN/위치 복귀) 완료 여부 — 선택 후에만 스윙 기록이 켜진다.
    @State private var started = false

    /// 티/그린 도착 판정 반경(m). 티박스·그린 크기 + GPS 오차를 감안.
    private let arriveRadius: CLLocationDistance = 30
    /// GPS 수평 정확도가 이보다 나쁘면 자동 전환 판정을 쉰다(오탐 방지).
    private let maxAccuracy: CLLocationAccuracy = 20

    var body: some View {
        Group {
            if started {
                roundBody
            } else {
                startPicker
            }
        }
        .onDisappear {
            #if os(watchOS)
            if started { swing.stop() }
            #endif
        }
    }

    // MARK: - 시작 홀 선택

    /// 가장 가까운 홀(티 우선, 없으면 그린 기준)과 거리. 3km 밖이면 nil.
    private var nearestHole: (index: Int, number: Int, meters: Int)? {
        guard let loc = location.location else { return nil }
        var best: (Int, Int, Double)?
        for (i, h) in course.holes.enumerated() {
            let ref = h.tee?.clLocation ?? h.green.center.clLocation
            let d = loc.distance(from: ref)
            if best == nil || d < best!.2 { best = (i, h.number, d) }
        }
        guard let b = best, b.2 <= 3000 else { return nil }
        return (b.0, b.1, Int(b.2.rounded()))
    }

    private var startPicker: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("어디서 시작할까요?")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    begin(at: 0)
                } label: {
                    startLabel("OUT", "1번홀부터", color: .green)
                }
                if course.holes.count > 9 {
                    Button {
                        begin(at: course.holes.firstIndex(where: { $0.number == 10 }) ?? 9)
                    } label: {
                        startLabel("IN", "\(course.holes.first(where: { $0.number == 10 })?.number ?? 10)번홀부터", color: .cyan)
                    }
                }
                // 진행이 꼬였을 때: 나갔다 다시 들어오면 위치 기반으로 복귀 제안.
                // 홀아웃 직후엔 가장 가까운 그린이 방금 끝낸 홀이므로, 다음 홀 버튼을 함께 준다.
                if let n = nearestHole {
                    Button {
                        begin(at: n.index, resume: true)
                    } label: {
                        startLabel("\(n.number)번홀 복귀", "현재 위치 · \(n.meters)m", color: .orange)
                    }
                    if n.index + 1 < course.holes.count {
                        Button {
                            begin(at: n.index + 1)
                        } label: {
                            startLabel("\(course.holes[n.index + 1].number)번홀부터", "다음 홀", color: .yellow)
                        }
                    }
                }
                // 어느 홀이든 직접 선택 (복귀 제안이 다 틀렸을 때의 탈출구).
                Text("다른 홀 선택")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(Array(course.holes.enumerated()), id: \.element.id) { index, hole in
                        Button("\(hole.number)") {
                            begin(at: index)
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(.gray)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle(course.name)
    }

    private func startLabel(_ title: String, _ subtitle: String, color: Color) -> some View {
        VStack(spacing: 1) {
            Text(title).font(.headline).foregroundStyle(color)
            Text(subtitle).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// 선택한 홀에서 라운드 개시 — 이때부터 스윙 감지·샷 기록이 켜진다.
    private func begin(at index: Int, resume: Bool = false) {
        currentIndex = index
        // 새 라운드는 티 안내부터(티 좌표가 있을 때), 복귀는 홀 플레이 중이므로 바로 그린 거리.
        phase = (!resume && course.holes[index].tee != nil) ? .toTee : .play
        started = true
        #if os(watchOS)
        swing.courseName = course.name
        swing.locationProvider = { [weak location] in location?.location }
        swing.currentHoleNumber = course.holes[index].number
        swing.start()
        #endif
    }

    // MARK: - 라운드 본 화면

    private var roundBody: some View {
        TabView(selection: $currentIndex) {
            ForEach(Array(course.holes.enumerated()), id: \.element.id) { index, hole in
                Group {
                    if index == currentIndex, phase == .toTee, hole.tee != nil {
                        TeeGuideView(hole: hole, location: location)
                            .onTapGesture { phase = .play }
                    } else {
                        HoleDetailView(hole: hole, location: location)
                    }
                }
                .tag(index)
            }
        }
        #if os(watchOS)
        .tabViewStyle(.verticalPage)
        #else
        .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
        .onChange(of: currentIndex) { _ in
            // 수동 스와이프로 홀을 옮기면 플레이 화면부터 (자동 전환은 스스로 phase 를 정한다).
            if suppressPhaseReset { suppressPhaseReset = false } else { phase = .play }
            #if os(watchOS)
            if course.holes.indices.contains(currentIndex) {
                swing.currentHoleNumber = course.holes[currentIndex].number
            }
            #endif
        }
        .onReceive(location.$location) { loc in
            autoProgress(with: loc)
        }
        #if os(watchOS)
        // 기록 상태 표시: 샷 수 (스윙 감지가 도는 동안만)
        .overlay(alignment: .bottom) {
            if swing.running, let n = swing.currentRound?.shots.count, n > 0 {
                Text("⛳️ \(n)샷")
                    .font(.caption2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        #endif
    }

    private func autoProgress(with loc: CLLocation?) {
        guard let loc, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= maxAccuracy else { return }
        let hole = course.holes[currentIndex]

        switch phase {
        case .toTee:
            // 티 도착 → 그린 거리로 전환.
            if let tee = hole.tee, loc.distance(from: tee.clLocation) <= arriveRadius {
                phase = .play
                notify()
            }
        case .play:
            guard currentIndex + 1 < course.holes.count else { return }
            let next = course.holes[currentIndex + 1]
            // 그린 접근(홀아웃 간주) → 다음 홀로. 티 좌표가 있으면 티 안내부터.
            if loc.distance(from: hole.green.center.clLocation) <= arriveRadius {
                advance(to: next.tee != nil ? .toTee : .play)
            }
            // 안전망: 그린 접근을 놓쳤어도(볼 픽업 등) 다음 티에 도착하면 전환.
            else if let nextTee = next.tee, loc.distance(from: nextTee.clLocation) <= arriveRadius {
                advance(to: .play)
            }
        }
    }

    private func advance(to newPhase: Phase) {
        suppressPhaseReset = true
        phase = newPhase
        currentIndex += 1
        notify()
    }

    private func notify() {
        #if os(watchOS)
        WKInterfaceDevice.current().play(.success)
        #endif
    }
}

/// 티박스까지 거리 + 방향 안내 (홀아웃 후 다음 티 찾아갈 때).
struct TeeGuideView: View {
    let hole: Hole
    @ObservedObject var location: LocationManager

    private var teeDistance: Int? {
        guard let loc = location.location, let tee = hole.tee else { return nil }
        return Int(loc.distance(from: tee.clLocation).rounded())
    }

    private var bearing: Double? {
        guard let loc = location.location, let tee = hole.tee else { return nil }
        return loc.bearing(to: tee.clLocation)
    }

    var body: some View {
        Group {
            if let d = teeDistance {
                #if os(iOS)
                VStack(spacing: 12) {
                    header(d)
                    Spacer()
                    AimCompass(bearing: bearing, heading: location.heading, color: .cyan)
                    Spacer()
                }
                .padding()
                #else
                ScrollView {
                    VStack(spacing: 6) {
                        header(d)
                        AimCompass(bearing: bearing, heading: location.heading, color: .cyan)
                            .padding(.top, 4)
                        Text("도착하면 그린 거리로 전환 · 탭하면 바로 전환")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 4)
                }
                #endif
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("GPS 수신 중…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("\(hole.number)번홀")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func header(_ d: Int) -> some View {
        VStack(spacing: 6) {
            Text("\(d)")
                .font(.system(size: 50, weight: .bold, design: .rounded))
                .foregroundStyle(.cyan)
                .contentTransition(.numericText())
            Text("티박스 · m")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
