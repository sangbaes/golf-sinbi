import SwiftUI
import CoreLocation
#if os(iOS)
import UniformTypeIdentifiers
#endif

struct ContentView: View {
    @StateObject private var location = LocationManager()
    @StateObject private var store = CourseStore()
    @State private var selectedCourseID: Course.ID?

    /// 현재 선택된 코스 (없으면 첫 코스로 폴백).
    private var selectedCourse: Course? {
        store.courses.first(where: { $0.id == selectedCourseID }) ?? store.courses.first
    }

    var body: some View {
        Group {
            switch location.authorizationStatus {
            case .notDetermined:
                RequestPermissionView { location.requestAuthorization() }
            case .denied, .restricted:
                MessageView(text: "위치 권한이 꺼져 있어요.\n설정에서 위치 접근을 허용해 주세요.")
            default:
                authorizedBody
            }
        }
        .onAppear {
            location.start()
            if selectedCourseID == nil { selectedCourseID = store.courses.first?.id }
        }
    }

    /// 위치 권한 허용 후의 본화면.
    @ViewBuilder
    private var authorizedBody: some View {
        #if os(iOS)
        // 아이폰: 스윙 연습 / 라운딩 두 갈래 탭.
        TabView {
            NavigationStack {
                RoundHistoryView(filter: .practice, showsSwingCamLink: true)
            }
            .tabItem { Label("스윙 연습", systemImage: "figure.golf") }

            NavigationStack {
                roundingHome
            }
            .tabItem { Label("라운딩", systemImage: "flag.fill") }
        }
        #else
        NavigationStack {
            roundingHome
        }
        #endif
    }

    /// 코스/라운드 쪽 홈(워치는 이게 루트).
    @ViewBuilder
    private var roundingHome: some View {
        if let course = selectedCourse {
            if let n = DebugConfig.previewHoleNumber,
               let hole = course.holes.first(where: { $0.number == n }) {
                HoleDetailView(hole: hole, location: location)
            } else {
                CourseView(course: course,
                           courses: store.courses,
                           selectedCourseID: $selectedCourseID,
                           location: location)
            }
        } else {
            MessageView(text: "코스 데이터가 없습니다.\ncourses.json 을 확인하세요.")
        }
    }
}

/// 1~18번홀을 현재 위치 기준 중앙 거리와 함께 목록으로 보여준다.
struct CourseView: View {
    let course: Course
    let courses: [Course]
    @Binding var selectedCourseID: Course.ID?
    @ObservedObject var location: LocationManager

    #if os(iOS)
    @State private var showCourseImporter = false
    @State private var showImageImporter = false
    @State private var importMessage: String?
    #endif

    /// 1번홀 티까지의 거리(=티에 서 있을 때의 GPS 오차)와 기기 보고 정확도.
    /// 티 좌표가 없거나 300m 밖이면 nil → 표시 안 함.
    private var teeCheck: (distance: Int, accuracy: Int?)? {
        guard let loc = location.location,
              let tee = course.holes.first(where: { $0.number == 1 })?.tee else { return nil }
        let d = loc.distance(from: tee.clLocation)
        guard d <= 300 else { return nil }
        let acc = location.horizontalAccuracy.map { Int($0.rounded()) }
        return (Int(d.rounded()), acc)
    }

    var body: some View {
        List {
            #if os(iOS)
            // 아이폰 라운딩 탭: 라운드 기록 분석 (연습 기록은 스윙 연습 탭에).
            Section {
                NavigationLink {
                    RoundHistoryView(filter: .rounds)
                } label: {
                    Label("라운드 기록", systemImage: "chart.bar.doc.horizontal")
                }
            }
            #endif
            #if os(watchOS)
            Section {
                NavigationLink {
                    SwingTempoView(location: location)
                } label: {
                    Label("스윙 템포", systemImage: "figure.golf")
                }
            }
            // 워치: 툴바 메뉴가 좁으므로 코스 선택을 리스트 상단 Picker 로.
            if courses.count > 1 {
                Section {
                    Picker("코스", selection: $selectedCourseID) {
                        ForEach(courses) { c in
                            Text(c.name).tag(Optional(c.id))
                        }
                    }
                }
            }
            #endif
            Section {
                NavigationLink {
                    RoundView(course: course, location: location)
                } label: {
                    Label("라운드 시작", systemImage: "flag.checkered")
                }
            }
            // 1번홀 티 좌표가 있고 근처(300m 이내)에 있으면 GPS 오차 점검 표시.
            if let check = teeCheck {
                Section {
                    HStack(spacing: 8) {
                        Label("티박스 오차", systemImage: "scope")
                            .font(.caption2)
                        Spacer()
                        Text("\(check.distance)m")
                            .font(.title3)
                            .monospacedDigit()
                            .foregroundStyle(check.distance <= 8 ? Color.green : Color.orange)
                        if let acc = check.accuracy {
                            Text("±\(acc)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("1번홀 티박스에 서서 확인하세요")
                        .font(.caption2)
                }
            }
            #if os(iOS)
            // 홀 목록은 아이폰에서만 — 워치는 라운드 시작(OUT/IN/복귀)으로 진입한다.
            Section {
                ForEach(course.holes) { hole in
                    NavigationLink {
                        HoleDetailView(hole: hole, location: location)
                    } label: {
                        HoleRow(hole: hole, userLocation: location.location)
                    }
                }
            }
            // 각자 자기 코스를 올리는 시스템: 편집기(sinbiroum.com/golf-editor)에서 만든
            // 코스 JSON·홀맵 이미지를 파일 앱에서 가져온다. 워치로는 자동 전송.
            Section {
                Button {
                    showCourseImporter = true
                } label: {
                    Label("코스 가져오기 (JSON)", systemImage: "square.and.arrow.down")
                }
                Button {
                    showImageImporter = true
                } label: {
                    Label("홀맵 이미지 가져오기", systemImage: "photo.on.rectangle")
                }
            } header: {
                Text("코스 관리")
            } footer: {
                Text(importMessage ?? "sinbiroum.com/golf-editor 에서 만든 코스 파일을 가져오면 워치에도 자동으로 전송됩니다.")
                    .font(.caption2)
            }
            #endif
        }
        .navigationTitle(course.name)
        #if os(iOS)
        .toolbar {
            // 코스가 둘 이상일 때만 제목 자리에 드롭다운 메뉴를 노출.
            if courses.count > 1 {
                ToolbarItem(placement: .principal) {
                    Menu {
                        Picker("코스", selection: $selectedCourseID) {
                            ForEach(courses) { c in
                                Text(c.name).tag(Optional(c.id))
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(course.name).font(.headline)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .fileImporter(isPresented: $showCourseImporter,
                      allowedContentTypes: [.json],
                      allowsMultipleSelection: true) { result in
            importCourses((try? result.get()) ?? [])
        }
        .fileImporter(isPresented: $showImageImporter,
                      allowedContentTypes: [.png, .jpeg],
                      allowsMultipleSelection: true) { result in
            importHoleImages((try? result.get()) ?? [])
        }
        #endif
    }

    #if os(iOS)
    /// 코스 JSON 가져오기: 검증 후 Documents/courses 에 복사 → 목록 갱신 → 워치 전송.
    private func importCourses(_ urls: [URL]) {
        var names: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let cs = CourseStore.decodeCourses(at: url)
            guard !cs.isEmpty else { continue }
            let dest = UserContent.coursesDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
            names.append(contentsOf: cs.map(\.name))
        }
        if names.isEmpty {
            importMessage = "가져올 수 있는 코스가 없습니다. 편집기에서 저장한 JSON 인지 확인하세요."
        } else {
            importMessage = "가져옴: \(names.joined(separator: ", ")) — 워치로 전송 중"
            NotificationCenter.default.post(name: UserContent.updatedNote, object: nil)
            SyncManager.shared.sendUserContentToWatch()
        }
    }

    /// 홀맵 이미지 가져오기: Documents/holemaps 에 복사(파일명은 코스 JSON 의 image.file 과 일치해야 함).
    private func importHoleImages(_ urls: [URL]) {
        var n = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let dest = UserContent.holemapsDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { n += 1 }
        }
        importMessage = n > 0 ? "이미지 \(n)장 가져옴 — 워치로 전송 중" : "이미지를 가져오지 못했습니다."
        if n > 0 {
            NotificationCenter.default.post(name: UserContent.updatedNote, object: nil)
            SyncManager.shared.sendUserContentToWatch()
        }
    }
    #endif
}

/// 리스트 한 줄: 홀 번호 · Par · 그린 중앙 거리.
struct HoleRow: View {
    let hole: Hole
    let userLocation: CLLocation?

    var body: some View {
        HStack(spacing: 8) {
            Text("\(hole.number)")
                .font(.headline)
                .frame(minWidth: 22, alignment: .leading)
            Text("Par \(hole.par)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            if let loc = userLocation {
                let d = Int(loc.distance(from: hole.green.center.clLocation).rounded())
                Text("\(d)")
                    .font(.title3)
                    .monospacedDigit()
                Text("m")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("--")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 상세: 큰 중앙 거리 + 앞/뒤 + 그린 방향 나침반 화살표.
struct HoleDetailView: View {
    let hole: Hole
    @ObservedObject var location: LocationManager

    private var distances: HoleDistances? {
        guard let loc = location.location else { return nil }
        return HoleDistances(from: loc, to: hole.green)
    }

    /// 그린 중앙을 향하는 진북 기준 방위각.
    private var bearing: Double? {
        guard let loc = location.location else { return nil }
        return loc.bearing(to: hole.green.center.clLocation)
    }

    /// 홀맵 표시 가능 여부 (이미지 + 티 좌표 + 변환 성립).
    private var hasHoleMap: Bool {
        HoleImageTransform(hole: hole) != nil && hole.image.map { HoleMapView.bundledImage($0.file) != nil } == true
    }

    var body: some View {
        Group {
            #if os(watchOS)
            // 워치: 위성 지도가 기본 홀 화면 — 거리·방향은 상단 반투명 오버레이(1/4 이하).
            HoleSatelliteView(hole: hole, location: location)
            #else
            if let d = distances {
                // 아이폰: 거리 헤더는 위, 홀맵(가져온 이미지가 있으면) 또는 화살표는 중앙.
                VStack(spacing: 12) {
                    distanceHeader(d)
                    Spacer()
                    if hasHoleMap {
                        HoleMapView(hole: hole, location: location)
                    } else {
                        AimCompass(bearing: bearing, heading: location.heading)
                    }
                    Spacer()
                }
                .padding()
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("GPS 수신 중…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .navigationTitle("\(hole.number)번홀")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func distanceHeader(_ d: HoleDistances) -> some View {
        VStack(spacing: 6) {
            Text("\(d.center)")
                .font(.system(size: 50, weight: .bold, design: .rounded))
                .foregroundStyle(.green)
                .contentTransition(.numericText())
            Text("중앙 · m")
                .font(.caption2)
                .foregroundStyle(.secondary)

            // 앞/뒤를 따로 찍은 경우에만 표시 (중앙만 찍었으면 생략).
            if d.front != d.center || d.back != d.center {
                HStack {
                    labeled("앞", d.front)
                    Spacer()
                    labeled("뒤", d.back)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func labeled(_ label: String, _ value: Int) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text("\(value)").font(.title3).monospacedDigit()
        }
    }
}

/// 기기 방향(heading) 대비 그린 중앙 방향(bearing)을 가리키는 긴 직선 화살표.
struct AimCompass: View {
    let bearing: Double?
    let heading: CLLocationDirection?
    var color: Color = .green

    #if os(watchOS)
    private let arrowSize: CGFloat = 116
    #else
    private let arrowSize: CGFloat = 260
    #endif

    var body: some View {
        VStack(spacing: 8) {
            if let bearing {
                // heading 이 있으면 기기 방향 대비 상대각, 없으면 진북(위쪽) 기준.
                AimArrow(angle: bearing - (heading ?? 0), color: color)
                    .frame(width: arrowSize, height: arrowSize)
                    .animation(.easeInOut(duration: 0.2), value: heading)

                label(bearing: bearing)
            }
        }
    }

    @ViewBuilder
    private func label(bearing: Double) -> some View {
        #if os(watchOS)
        if heading == nil {
            Text("방위 \(Int(bearing.rounded()))° · 손목 들어 나침반 보정")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        } else {
            Text("그린 방향")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        #else
        // 아이폰: 손목 관련 문구 없이.
        Text(heading == nil ? "방위 \(Int(bearing.rounded()))°" : "그린 방향")
            .font(.footnote)
            .foregroundStyle(.secondary)
        #endif
    }
}

/// 위쪽(0°)을 기준으로 angle 만큼 시계방향 회전하는 긴 직선 화살표.
struct AimArrow: View {
    let angle: Double
    var color: Color = .green

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let cx = w / 2
            let side = min(w, h)
            let head = side * 0.15                 // 화살촉 크기(프레임 비례)
            let lineWidth = min(side * 0.052, 10)
            let topY = head * 0.5
            let botY = h - head * 0.5
            Path { p in
                // 몸통(직선)
                p.move(to: CGPoint(x: cx, y: botY))
                p.addLine(to: CGPoint(x: cx, y: topY))
                // 화살촉
                p.move(to: CGPoint(x: cx - head, y: topY + head))
                p.addLine(to: CGPoint(x: cx, y: topY))
                p.addLine(to: CGPoint(x: cx + head, y: topY + head))
            }
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .rotationEffect(.degrees(angle))
    }
}

struct RequestPermissionView: View {
    let action: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Text("그린까지 거리를 계산하려면\n위치 권한이 필요해요.")
                .multilineTextAlignment(.center)
                .font(.footnote)
            Button("위치 허용", action: action)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

struct MessageView: View {
    let text: String
    var body: some View {
        Text(text)
            .multilineTextAlignment(.center)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding()
    }
}
