import SwiftUI
#if os(iOS)
import AVKit
#endif

/// 기록 구분: 연습 세션(코스명 없음) vs 라운드(코스명 있음).
enum RoundFilter {
    case all, practice, rounds
}

/// 스윙/라운드 기록 목록 — 워치에서 동기화된 Documents/rounds JSON 을 읽는다.
/// 아이폰에서 분석용으로 쓰고, 코드 자체는 양 플랫폼에서 동작한다.
struct RoundHistoryView: View {
    var filter: RoundFilter = .all
    /// 연습 탭 홈으로 쓸 때 상단에 스윙 캠 진입을 함께 노출.
    var showsSwingCamLink = false

    @ObservedObject private var sync = SyncManager.shared
    @State private var rounds: [RoundLog] = []

    private var title: String {
        switch filter {
        case .all:      return "스윙 기록"
        case .practice: return "스윙 연습"
        case .rounds:   return "라운드 기록"
        }
    }

    var body: some View {
        List {
            #if os(iOS)
            if showsSwingCamLink {
                Section {
                    NavigationLink {
                        SwingCamView()
                    } label: {
                        Label("스윙 캠", systemImage: "video.fill")
                    }
                }
            }
            #endif
            if rounds.isEmpty {
                Text(filter == .rounds
                     ? "아직 라운드 기록이 없습니다.\n워치에서 라운드를 시작하면 자동으로 넘어옵니다."
                     : "아직 기록이 없습니다.\n워치에서 스윙 템포를 사용하면 자동으로 넘어옵니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(rounds) { r in
                NavigationLink {
                    RoundDetailView(round: r)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.courseName?.isEmpty == false ? r.courseName! : "연습 세션")
                                .font(.headline)
                            Text(Self.dateFmt.string(from: r.startedAt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(r.shots.count)샷")
                            .font(.title3)
                            .monospacedDigit()
                    }
                }
            }
            .onDelete { offsets in
                for i in offsets { RoundStorage.delete(rounds[i]) }
                rounds.remove(atOffsets: offsets)
            }
        }
        .navigationTitle(title)
        #if os(iOS)
        .toolbar {
            // 0샷 기록 일괄 정리 — 라운드 재시작 흔적 등. 진행 중일 수 있는 최근 12시간 기록은 남긴다.
            if !staleEmpties.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("0샷 \(staleEmpties.count)개 정리", role: .destructive) {
                        for r in staleEmpties { RoundStorage.delete(r) }
                        reload()
                    }
                }
            }
        }
        #endif
        .onAppear(perform: reload)
        .onChange(of: sync.receivedCount) { _ in reload() }
    }

    /// 지워도 안전한 빈 기록: 샷 0개 + 시작한 지 12시간 지남(진행 중 라운드 보호).
    private var staleEmpties: [RoundLog] {
        rounds.filter { $0.shots.isEmpty && $0.startedAt < Date().addingTimeInterval(-12 * 3600) }
    }

    private func reload() {
        let all = RoundStorage.allRounds()
        switch filter {
        case .all:      rounds = all
        case .practice: rounds = all.filter { $0.courseName?.isEmpty != false }
        case .rounds:   rounds = all.filter { $0.courseName?.isEmpty == false }
        }
    }

    static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M월 d일 (E) HH:mm"
        f.locale = Locale(identifier: "ko_KR")
        return f
    }()
}

/// 한 세션의 통계 + 샷 목록.
struct RoundDetailView: View {
    let round: RoundLog
    @State private var playClipURL: URL?

    private var shots: [ShotRecord] { round.shots }

    // MARK: 통계
    private var avgRatio: Double { avg(shots.map(\.ratio)) }
    private var avgBack: Double { avg(shots.map(\.backswing)) }
    private var avgDown: Double { avg(shots.map(\.downswing)) }
    /// 임팩트 g 는 800Hz 기록만(기본 센서 기록은 포화·저해상도라 제외).
    private var peakGs: [Double] { shots.filter(\.hasSwingAnalysis).map(\.peakAccelG) }
    private var shifts: [Double] { shots.compactMap(\.planeShiftDeg) }
    private var lifts: [Double] { shots.compactMap(\.backLiftDeg) }
    private var backDevs: [Double] { shots.compactMap(\.backPlaneDevDeg) }
    private var downArcs: [Double] { shots.compactMap(\.downArcM) }
    private var followArcs: [Double] { shots.compactMap(\.followArcM) }

    /// 구질: 시뮬 화면 판독값 우선, 과거 수동 라벨은 폴백 (2026-11-24 화면 인식으로 전환).
    private func effectiveShape(_ s: ShotRecord) -> String? {
        #if os(iOS)
        if let t = SimStore.load(for: s.id)?.shapeText { return t }
        #endif
        return s.shape?.korean
    }

    private var byShape: [(key: String, shots: [ShotRecord])] {
        var g: [String: [ShotRecord]] = [:]
        for s in shots {
            if let k = effectiveShape(s) { g[k, default: []].append(s) }
        }
        return g.map { (key: $0.key, shots: $0.value) }
            .sorted { $0.shots.count > $1.shots.count }
    }

    private func avg(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
    private func std(_ xs: [Double]) -> Double {
        guard xs.count > 1 else { return 0 }
        let m = avg(xs)
        return (xs.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(xs.count - 1)).squareRoot()
    }

    var body: some View {
        List {
            #if os(iOS)
            // 라운드 복습 샷 맵 — 위치 잡힌 샷이 2개 이상이면 자동 표시.
            if shots.filter(\.isLocated).count >= 2 {
                Section {
                    RoundShotMapView(shots: shots)
                        .frame(height: 340)
                        .listRowInsets(EdgeInsets())
                } header: {
                    Text("샷 맵")
                } footer: {
                    Text("실선 = 공 이동(20m↑, 홀 색) · 점선 = 이동·연습 스윙 · 점을 누르면 상세")
                }
            }
            #endif
            Section("요약") {
                stat("샷 수", "\(shots.count)")
                stat("평균 템포", String(format: "%.1f : 1", avgRatio))
                stat("백스윙 / 다운스윙", String(format: "%.2fs / %.2fs", avgBack, avgDown))
                if let maxG = peakGs.max() {
                    stat("임팩트 평균·최대", String(format: "%.1fg · %.1fg", avg(peakGs), maxG))
                }
                if !lifts.isEmpty {
                    stat("백스윙 들림 평균±σ", String(format: "%+.1f° ± %.1f°", avg(lifts), std(lifts)))
                }
                if !backDevs.isEmpty {
                    stat("백스윙 평면 이탈", String(format: "%.1f° ± %.1f°", avg(backDevs), std(backDevs)))
                }
                if !downArcs.isEmpty, !followArcs.isEmpty {
                    stat("아크 다운→팔로우", String(format: "%.2fm → %.2fm", avg(downArcs), avg(followArcs)))
                }
                if !shifts.isEmpty {
                    stat("궤도 Δ 평균±σ", String(format: "%+.1f° ± %.1f°", avg(shifts), std(shifts)))
                }
            }

            // 구질 라벨별 궤도 통계 (연습 모드 라벨이 있을 때) — 개인 임계값 캘리브레이션 재료
            // 클럽별 궤도 통계 — 클럽마다 표준 궤도가 다르므로 기본 분할 축
            let byClub = Dictionary(grouping: shots.filter { $0.club != nil }, by: { $0.club! })
            if !byClub.isEmpty {
                Section("클럽별 백스윙 들림") {
                    ForEach(ClubType.allCases, id: \.self) { club in
                        if let group = byClub[club] {
                            let ls = group.compactMap(\.backLiftDeg)
                            stat("\(club.korean) ×\(group.count)",
                                 ls.isEmpty ? "—" : String(format: "%+.1f° ± %.1f°", avg(ls), std(ls)))
                        }
                    }
                }
            }

            // 핵심 캘리브레이션: 구질별 백스윙 들림 (구질 = 시뮬 화면 판독, 수동 라벨 폴백)
            let shapeGroups = byShape
            if !shapeGroups.isEmpty {
                Section("구질별 백스윙 들림") {
                    ForEach(shapeGroups, id: \.key) { key, group in
                        let ls = group.compactMap(\.backLiftDeg)
                        stat("\(key) ×\(group.count)",
                             ls.isEmpty ? "—" : String(format: "%+.1f° ± %.1f°", avg(ls), std(ls)))
                    }
                }
                Section("구질별 아크 (다운→팔로우)") {
                    ForEach(shapeGroups, id: \.key) { key, group in
                        let d = group.compactMap(\.downArcM)
                        let f = group.compactMap(\.followArcM)
                        stat("\(key) ×\(group.count)",
                             d.isEmpty || f.isEmpty ? "—" : String(format: "%.2f → %.2fm", avg(d), avg(f)))
                    }
                }
            }

            // 홀별 샷 수 (라운드 기록일 때)
            let byHole = Dictionary(grouping: shots.filter { $0.holeNumber != nil }, by: { $0.holeNumber! })
            if !byHole.isEmpty {
                Section("홀별 샷") {
                    ForEach(byHole.keys.sorted(), id: \.self) { h in
                        stat("\(h)번홀", "\(byHole[h]!.count)샷")
                    }
                }
            }

            Section("샷 목록") {
                ForEach(shots) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(Self.timeFmt.string(from: s.date))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let h = s.holeNumber {
                                Text("\(h)번홀").font(.caption2).foregroundStyle(.secondary)
                            }
                            if let club = s.club {
                                Text(club.korean).font(.caption2).foregroundStyle(.blue)
                            }
                            if let shape = effectiveShape(s) {
                                Text(shape).font(.caption2).foregroundStyle(.orange)
                            }
                            #if os(iOS)
                            // 시뮬 화면 판독 결과 (클립 마지막 프레임 OCR)
                            if let sim = SimStore.load(for: s.id) {
                                if let c = sim.carryM {
                                    Text(String(format: "%.1fm", c))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.cyan)
                                }
                                if let path = sim.clubPath {
                                    Text(path)
                                        .font(.caption2)
                                        .foregroundStyle(path == "아웃-인" ? .orange : .mint)
                                }
                            }
                            // 스윙 캠 클립이 있으면 재생 버튼
                            if ClipStore.exists(for: s.id) {
                                Button {
                                    playClipURL = ClipStore.url(for: s.id)
                                } label: {
                                    Image(systemName: "play.circle.fill")
                                        .foregroundStyle(.blue)
                                }
                                .buttonStyle(.borderless)
                            }
                            #endif
                            Spacer()
                            Text(String(format: "%.1f : 1", s.ratio)).monospacedDigit()
                        }
                        HStack {
                            Text(String(format: "%.2fs / %.2fs", s.backswing, s.downswing))
                            if s.hasSwingAnalysis {
                                Text(String(format: "%.1fg", s.peakAccelG))
                            } else {
                                Text("기본 센서")
                            }
                            if let lift = s.backLiftDeg {
                                Text(String(format: "들림%+.1f°", lift))
                                    .foregroundStyle(abs(lift) <= 8 ? Color.secondary : Color.orange)
                            }
                            if let down = s.downArcM, let follow = s.followArcM {
                                Text(String(format: "아크%.2f→%.2f", down, follow))
                                    .foregroundStyle(follow >= down * 0.9 ? Color.secondary : Color.orange)
                            }
                            if let d = s.planeShiftDeg {
                                Text(String(format: "Δ%+.1f°", d))
                            }
                            Spacer()
                            if s.isLocated { Image(systemName: "location.fill").font(.caption2) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(round.courseName?.isEmpty == false ? round.courseName! : "연습 세션")
        #if os(iOS)
        .sheet(item: $playClipURL) { url in
            ClipPlayerSheet(url: url)
        }
        #endif
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
