#if os(watchOS)
import SwiftUI

/// 스윙 템포 트레이너: 스윙 직후 백스윙:다운스윙 비율을 크게 표시한다.
/// 감지된 스윙마다 현재 위치를 함께 라운드 로그로 기록한다(스코어 분석용).
struct SwingTempoView: View {
    @StateObject private var mgr = SwingSessionManager()
    @ObservedObject var location: LocationManager

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                if let s = mgr.lastSwing {
                    Text(String(format: "%.1f : 1", s.ratio))
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .foregroundStyle(.green)
                        .contentTransition(.numericText())
                    Text(String(format: "백스윙 %.2fs · 다운 %.2fs", s.backswing, s.downswing))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if s.basic {
                        // 800Hz 미지원 워치: 감지·위치·템포만 기록
                        Text("기본 센서 · 감지·템포만")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(format: "임팩트 %.1fg", s.peakAccelG))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    // 백스윙 들림: 탑으로 가며 평면이 가파라진 정도(+ = 들림, 슬라이스 원인)
                    if let lift = s.backLiftDeg {
                        Text(String(format: "들림 %+.1f°", lift))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(abs(lift) <= 8 ? Color.green : Color.orange)
                    }
                    // 스윙 아크: 다운 → 팔로우. 팔로우가 줄면 팔을 못 편 것(주황).
                    if let down = s.downArcM, let follow = s.followArcM {
                        Text(String(format: "아크 %.2f → %.2fm", down, follow))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(follow >= down * 0.9 ? Color.green : Color.orange)
                    }
                    HStack(spacing: 6) {
                        if let dev = s.backPlaneDevDeg {
                            Text(String(format: "백 이탈 %.1f°", dev))
                        }
                        if let shift = s.planeShiftDeg {
                            Text(String(format: "Δ %+.1f°", shift))
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                } else {
                    Text(mgr.running ? "스윙하세요" : "시작을 누르세요")
                        .font(.headline)
                        .padding(.vertical, 14)
                }

                // 구질 입력은 수동 라벨에서 스윙 캠의 시뮬 화면 판독으로 완전 전환됨(2026-11-24).

                Button(mgr.running ? "정지" : "시작") {
                    mgr.running ? mgr.stop() : mgr.start()
                }
                .buttonStyle(.borderedProminent)
                .tint(mgr.running ? .red : .green)

                // 사용 클럽 — 이후 샷에 기록된다. 세션 도중 바꿔도 됨(클럽 교체 연습).
                Picker("클럽", selection: $mgr.club) {
                    ForEach(ClubType.allCases, id: \.self) { c in
                        Text(c.korean).tag(c)
                    }
                }
                .pickerStyle(.navigationLink)
                .font(.caption2)

                if mgr.running {
                    HStack(spacing: 4) {
                        Text(mgr.statusText)
                        if mgr.highRate {
                            Text("800Hz")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.25), in: Capsule())
                                .foregroundStyle(.green)
                        } else if mgr.basicMode {
                            Text("기본")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.gray.opacity(0.3), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                // 라운드 기록 상태: 기록된 샷 수 + 마지막 샷의 위치 확보 여부.
                if let round = mgr.currentRound, !round.shots.isEmpty {
                    let located = round.locatedShotCount
                    HStack(spacing: 4) {
                        Image(systemName: located == round.shots.count ? "location.fill" : "location.slash")
                            .foregroundStyle(located == round.shots.count ? Color.green : Color.orange)
                        Text("\(round.shots.count)샷 기록 · 위치 \(located)/\(round.shots.count)")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if let e = mgr.errorText {
                    Text(e).font(.caption2).foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                if !mgr.swings.isEmpty {
                    Divider().padding(.vertical, 2)
                    Text("최근 스윙 \(mgr.swings.count)회")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(mgr.swings.prefix(8)) { s in
                        HStack {
                            Text(String(format: "%.1f : 1", s.ratio))
                                .font(.footnote)
                                .monospacedDigit()
                            Spacer()
                            Text(String(format: "%.2f / %.2fs", s.backswing, s.downswing))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("스윙 템포")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // 스윙 순간의 위치를 라운드 로그에 스냅샷하기 위한 공급자 연결.
            mgr.locationProvider = { [weak location] in location?.location }
        }
        .onDisappear { if mgr.running { mgr.stop() } }
    }

}
#endif
