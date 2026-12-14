import Foundation

/// 사용자 콘텐츠 저장 위치 — "각자 자기 코스를 올리는" 시스템의 로컬 저장소.
/// 아이폰: 파일 앱에서 가져온 코스 JSON·홀맵 이미지가 저장되고 워치로 동기화된다.
/// 워치: 폰에서 전송받은 파일이 같은 구조로 저장된다.
enum UserContent {
    static var coursesDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("courses", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var holemapsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("holemaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 코스/홀맵 파일이 추가·갱신됐을 때 쏘는 알림(스토어 리로드 트리거).
    static let updatedNote = Notification.Name("userContentUpdated")
}

/// 번들 courses.json + 사용자가 가져온 코스(Documents/courses/*.json)를 병합해 제공한다.
/// 같은 이름의 코스는 가져온 쪽이 번들을 덮는다.
final class CourseStore: ObservableObject {
    @Published private(set) var courses: [Course] = []

    init() {
        load()
        NotificationCenter.default.addObserver(forName: UserContent.updatedNote,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.load()
        }
    }

    func load() {
        var merged: [Course] = bundledCourses()
        for c in importedCourses() {
            if let i = merged.firstIndex(where: { $0.name == c.name }) {
                merged[i] = c
            } else {
                merged.append(c)
            }
        }
        courses = merged
    }

    private func bundledCourses() -> [Course] {
        guard let url = Bundle.main.url(forResource: "courses", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Course].self, from: data) else { return [] }
        return list
    }

    private func importedCourses() -> [Course] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: UserContent.coursesDir, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .flatMap { Self.decodeCourses(at: $0) }
    }

    /// 파일 하나에서 코스 목록을 읽는다 — 편집기 내보내기(코스 1개 객체)와 배열 둘 다 지원.
    static func decodeCourses(at url: URL) -> [Course] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let list = try? JSONDecoder().decode([Course].self, from: data) { return list }
        if let one = try? JSONDecoder().decode(Course.self, from: data) { return [one] }
        return []
    }
}
