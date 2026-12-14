#if os(iOS)
import Foundation
import AVFoundation
import Vision

/// 스윙 클립에서 시뮬레이터 화면의 결과를 판독한다.
/// - 비거리: 공이 멈춘 뒤 확정 → 영상 "마지막" 프레임부터 역순으로 읽는다.
/// - 데이터 바(하단): 비거리|캐리|최고높이|볼스피드|방향각|발사각|사이드스핀|백스핀
/// - 상세 패널(끝부분에 뜨면): 클럽 패스(인-아웃/아웃-인)·스핀 — 궤도 캘리브레이션 정답지.
/// 여러 프레임을 스캔해 먼저(=마지막 프레임에서) 찾은 값을 우선으로 병합한다.
enum SimReader {

    static func read(clipURL: URL, shotID: UUID) async -> SimResult? {
        let asset = AVURLAsset(url: clipURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        let dur = asset.duration.seconds
        guard dur > 1 else { return nil }

        var carry: Double?
        var ballSpeed: Double?, launch: Double?, backSpin: Double?
        var direction: Double?, sideSpin: Double?
        var clubPath: String?
        var shapeText: String?
        var raws: [String] = []

        // 마지막 프레임부터 역순. 구질·상세 패널이 뜬 프레임은 결과 확정 화면이므로
        // 그 프레임의 값으로 전부 덮어쓰고 종료한다(다음 스윙이 이어져 뒤 프레임이
        // 다른 샷의 비행 중 화면일 수 있음). 패널 없는 프레임은 "뒤쪽 우선" 병합.
        // 가로 거치로 찍혀 영상이 누워 있는 클립 대비: 첫 프레임에서 회전을 탐지해 재사용.
        var orientation: CGImagePropertyOrientation?
        for offset in [0.15, 0.9, 1.8, 3.0, 4.5, 6.0] {
            let t = CMTime(seconds: max(0, dur - offset), preferredTimescale: 600)
            guard let cg = try? gen.copyCGImage(at: t, actualTime: nil) else { continue }
            let tokens: [Token]
            if let o = orientation {
                tokens = ocrTokens(cg, orientation: o)
            } else {
                let (best, o) = bestOrientationTokens(cg)
                tokens = best
                orientation = o
            }
            let frameShape = findShape(tokens)
            let authoritative = frameShape != nil   // 결과 패널이 뜬 프레임

            if clubPath == nil || authoritative {
                clubPath = findClubPath(tokens) ?? clubPath
            }
            if shapeText == nil { shapeText = frameShape }
            for t in tokens {
                for (lr, v) in rpmValues(t.text) {
                    if let lr { if sideSpin == nil || authoritative { sideSpin = lr == "L" ? -v : v } }
                    else if (backSpin == nil || authoritative), (300...15000).contains(v) { backSpin = v }
                }
            }

            // 데이터 바: 숫자가 가장 많은 가로줄
            if let row = dataRow(tokens) {
                let subs = row.flatMap { $0.text.split(separator: " ").map(String.init) }
                    .filter { !$0.contains(":") }
                raws.append(subs.joined(separator: "|"))
                var plains: [Double] = []
                for s in subs {
                    if let v = Double(s) {
                        plains.append(v)
                    } else if let (lr, v) = lrValue(s) {
                        // L/R 값: 작으면 방향각, 크면 사이드스핀
                        if v < 50 { if direction == nil || authoritative { direction = lr == "L" ? -v : v } }
                        else if sideSpin == nil || authoritative { sideSpin = lr == "L" ? -v : v }
                    }
                }
                // 열 순서(확정): [0]비거리 [1]캐리 [2]최고높이 [3]볼스피드 [4]발사각 ([5]백스핀)
                if carry == nil || authoritative, let v = plains.first, (3...400).contains(v) { carry = v }
                if ballSpeed == nil || authoritative, plains.count > 3, (15...100).contains(plains[3]) { ballSpeed = plains[3] }
                if launch == nil || authoritative, plains.count > 4, (0...60).contains(plains[4]) { launch = plains[4] }
                if backSpin == nil || authoritative, plains.count >= 5, let last = plains.last,
                   (300...15000).contains(last) { backSpin = last }
            }

            if authoritative { break }                                     // 확정 화면을 읽었으면 끝
            if carry != nil, clubPath != nil, shapeText != nil { break }   // 충분히 모였으면 종료
        }

        guard carry != nil || clubPath != nil || shapeText != nil || !raws.isEmpty else { return nil }
        return SimResult(shotID: shotID, date: Date(), carryM: carry,
                         ballSpeedMs: ballSpeed, launchDeg: launch, backSpinRpm: backSpin,
                         directionDeg: direction, sideSpinRpm: sideSpin,
                         clubPath: clubPath, shapeText: shapeText, raw: raws.joined(separator: " ∥ "))
    }

    // MARK: - OCR

    private struct Token { let x: Double; let y: Double; let text: String }

    private static func ocrTokens(_ cg: CGImage,
                                  orientation: CGImagePropertyOrientation = .up) -> [Token] {
        var tokens: [Token] = []
        let req = VNRecognizeTextRequest { r, _ in
            for obs in (r.results as? [VNRecognizedTextObservation]) ?? [] {
                guard let top = obs.topCandidates(1).first, top.confidence > 0.4 else { continue }
                let b = obs.boundingBox
                tokens.append(Token(x: b.midX, y: b.midY, text: top.string))
            }
        }
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ko-KR", "en-US"]
        try? VNImageRequestHandler(cgImage: cg, orientation: orientation).perform([req])
        return tokens
    }

    /// 영상이 누워 저장된 클립(가로 거치 + 세로 고정 녹화) 대비 — 그대로/우회전/좌회전
    /// 세 방향으로 OCR 해 숫자 토큰이 가장 많은 방향을 고른다.
    private static func bestOrientationTokens(_ cg: CGImage) -> ([Token], CGImagePropertyOrientation) {
        func numeric(_ ts: [Token]) -> Int {
            ts.filter { $0.text.range(of: #"\d"#, options: .regularExpression) != nil }.count
        }
        var best = ocrTokens(cg)
        var bestO = CGImagePropertyOrientation.up
        if numeric(best) >= 5 { return (best, bestO) }   // 똑바로 찍힌 일반 경우 조기 종료
        for o in [CGImagePropertyOrientation.right, .left] {
            let ts = ocrTokens(cg, orientation: o)
            if numeric(ts) > numeric(best) { best = ts; bestO = o }
        }
        return (best, bestO)
    }

    /// 숫자 토큰이 가장 많은 가로줄(시뮬 데이터 바). 3개 미만이면 nil.
    private static func dataRow(_ tokens: [Token]) -> [Token]? {
        var rows: [[Token]] = []
        for t in tokens.sorted(by: { $0.y > $1.y }) {
            if var last = rows.last, let ref = last.first, abs(ref.y - t.y) < 0.025 {
                last.append(t); rows[rows.count - 1] = last
            } else {
                rows.append([t])
            }
        }
        func numeric(_ row: [Token]) -> Int {
            row.filter { !$0.text.contains(":") &&
                $0.text.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) != nil }.count
        }
        guard let best = rows.max(by: { numeric($0) < numeric($1) }), numeric(best) >= 3 else { return nil }
        return best.sorted { $0.x < $1.x }
    }

    // MARK: - 패턴 파싱

    /// "L10.6" / "R623" → (방향, 값)
    private static func lrValue(_ s: String) -> (String, Double)? {
        guard let m = s.range(of: #"^([LR])(\d+(\.\d+)?)$"#, options: .regularExpression) else { return nil }
        let str = String(s[m])
        let lr = String(str.prefix(1))
        guard let v = Double(str.dropFirst()) else { return nil }
        return (lr, v)
    }

    /// "L1817rpm", "2051rpm" 류 — (L/R 또는 nil, 값) 목록.
    private static func rpmValues(_ s: String) -> [(String?, Double)] {
        var out: [(String?, Double)] = []
        let ns = s as NSString
        guard let re = try? NSRegularExpression(pattern: #"([LR]?)(\d{3,5})\s*r[pm]+"#,
                                                options: [.caseInsensitive]) else { return out }
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let lr = ns.substring(with: m.range(at: 1))
            if let v = Double(ns.substring(with: m.range(at: 2))) {
                out.append((lr.isEmpty ? nil : lr, v))
            }
        }
        return out
    }

    /// 화면의 구질 표기 — 긴 조합어 우선 매칭. 한 글자 단어(훅/풀)는 오탐 방지를 위해
    /// 토큰이 그 단어뿐이거나 "구질" 라벨이 함께 있는 프레임에서만 인정한다.
    private static func findShape(_ tokens: [Token]) -> String? {
        let hasShapeLabel = tokens.contains { $0.text.contains("구질") }
        // 조합어가 "푸시 훅"처럼 토큰이 쪼개져 들어오면 개별 매칭이 "푸시"로 오인하므로
        // 전체 텍스트를 이어붙인 문자열에서 조합어를 먼저 찾는다.
        let joined = tokens.map { $0.text.replacingOccurrences(of: " ", with: "") }.joined()
        for w in ["푸시슬라이스", "풀슬라이스", "푸시훅", "풀훅"] where joined.contains(w) {
            return w
        }
        let long = ["스트레이트", "슬라이스", "드로우", "페이드", "푸시"]
        let short = ["훅", "풀"]
        for t in tokens {
            let s = t.text.replacingOccurrences(of: " ", with: "")
            for w in long where s.contains(w) {
                // "스트레이트"는 클럽 패스 값과 겹치므로 구질 라벨이 있을 때만
                if w == "스트레이트" && !hasShapeLabel { continue }
                return w
            }
        }
        for t in tokens {
            let s = t.text.replacingOccurrences(of: " ", with: "").trimmingCharacters(in: .punctuationCharacters)
            for w in short where s == w || (hasShapeLabel && s.hasSuffix(w) && s.count <= 4) {
                return w
            }
        }
        return nil
    }

    /// 상세 패널의 클럽 패스("인-아웃"/"아웃-인"/"스트레이트") — 공백·OCR 변형 허용.
    private static func findClubPath(_ tokens: [Token]) -> String? {
        for t in tokens {
            let s = t.text.replacingOccurrences(of: " ", with: "")
            if s.contains("아웃-인") || s.contains("아웃—인") { return "아웃-인" }
            if s.contains("인-아웃") || s.contains("인—아웃") { return "인-아웃" }
            if s.contains("스트레이트"), tokens.contains(where: { $0.text.contains("패스") }) {
                return "스트레이트"
            }
        }
        return nil
    }
}
#endif
