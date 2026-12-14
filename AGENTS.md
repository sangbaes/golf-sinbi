# AI 개발 가이드 (AGENTS.md)

> 이 문서는 **여러분이 쓰는 AI 코딩 도우미**(Claude Code, Cursor, Copilot, ChatGPT 등)가
> 읽도록 쓴 안내서입니다. 레포를 연 뒤 AI에게 "AGENTS.md 읽고 시작해"라고 말하면
> 이 레포의 구조·데이터 규칙·확장 방법을 알고 작업합니다.
> 사람이 읽어도 됩니다 — 이 레포의 SDK 문서 역할을 합니다.

## 1. 이 레포가 하는 일

애플워치 골프 거리 앱 **GolfSinbi(골프거리)** 의 전체 소스입니다. 세 부분으로 나뉩니다.

- **앱** (`Sources/`, `project.yml`) — 아이폰 + 애플워치. 그린 거리, 위성지도, 스윙 감지·샷 기록 (§10)
- **코스 편집기** (`editor/index.html`) — 위성지도에서 그린을 클릭해 코스 파일을 만듦 (§5)
- **코스 데이터** (`courses/`) — 공개 코스 좌표 (§3)

```
위성지도에서 그린 클릭 (editor/index.html)
        │  JSON 저장
        ▼
courses/<코스명>.json  ──▶  아이폰 파일 앱  ──▶  GolfSinbi 아이폰 앱 [코스 가져오기]
                                                      │ 자동 전송
                                                      ▼
                                                  애플워치: 그린 거리 표시
```

코스 파일 형식(§3)만 지키면, 편집기 대신 무엇으로 만들어도 앱에서 동작합니다.

## 2. 파일 구조

| 경로 | 내용 | 손대도 되나 |
|---|---|---|
| `Sources/` | 앱 Swift 소스 (아이폰·워치 공용, `#if os(...)` 로 분기) | ✅ (§10) |
| `project.yml` | XcodeGen 프로젝트 정의 — `.xcodeproj` 의 원본 | ✅ 파일 추가 시 `xcodegen generate` |
| `Config/Base.xcconfig` | 공개 기본 빌드 설정 | 기본값 변경 시만 |
| `Config/Local.xcconfig` | 개인 설정(팀 ID·번들 ID·지도 키) — **커밋 금지** | ✅ 각자 작성 |
| `editor/index.html` | 코스 편집기. 빌드 없는 단일 HTML (HTML+CSS+JS 한 파일) | ✅ |
| `editor/vendor/map.js`, `map.css` | Leaflet 1.9.4 **이름만 바꾼 사본** | ❌ 수정·이름 변경 금지 (아래 §6) |
| `courses/*.json` | 공개 코스 데이터 (파일 하나 = 코스 배열) | ✅ 추가·수정 |
| `courses/index.json`, `Resources/courses.json`, `editor/courses.json` | 스크립트가 만드는 목록·묶음 | ❌ 직접 편집 금지 — 스크립트로 재생성 |
| `schema/course.schema.json` | 코스 JSON 스키마 (정식 명세) | 형식을 바꿀 때만 |
| `scripts/build_index.py` | 검증 + 목록·묶음 생성 | ✅ |

## 3. 코스 데이터 형식 (가장 중요)

정식 명세는 `schema/course.schema.json`. 요약:

```json
[
  {
    "name": "스카이밸리-레이크",
    "source": "satellite_manual",
    "verified": false,
    "holes": [
      {
        "number": 1,
        "par": 4,
        "green": {
          "center": { "lat": 37.123456, "lon": 127.123456 },
          "front":  { "lat": 37.123400, "lon": 127.123400 },
          "back":   { "lat": 37.123500, "lon": 127.123500 }
        },
        "tee": { "lat": 37.120000, "lon": 127.120000 }
      }
    ]
  }
]
```

**앱이 실제로 읽는 필드:** `name`, `holes[].number`, `holes[].par`, `holes[].green.center`
(필수), `green.front`/`green.back`, `tee` (선택).

**규칙 — AI가 데이터를 만들거나 고칠 때 반드시 지킬 것:**

1. 좌표는 **WGS84 위경도(십진수)**. 소수점 6자리(약 0.1m)면 충분합니다.
2. `green.center` 는 모든 홀에 필수. `front`/`back` 이 없으면 앱은 center 로 대신합니다.
3. `tee` 가 있으면 앱이 **티 도착을 감지해 홀을 자동으로 넘깁니다**. 없어도 동작합니다.
4. `number` 는 코스 안에서 중복 없이. 9홀 코스는 1~9. 27홀 골프장은 9홀씩 코스를 나눠
   `"골프장-코스"` 이름으로 각각 저장합니다 (예: `스카이밸리-레이크`, `스카이밸리-마운틴`).
5. 정의되지 않은 필드는 앱이 **무시**합니다. 새 정보(벙커, 해저드 등)를 넣고 싶으면
   새 필드를 추가해도 앱이 깨지지 않습니다. 단 앱이 그 값을 쓰지는 않습니다.
6. `source` 는 정직하게: 위성사진 클릭이면 `satellite_manual`, 현장에서 GPS로 잰 값이면
   `field_gps`, AI가 이미지에서 추정한 값이면 `ai_draft`. 실제 라운드에서 거리를 확인했으면
   `verified: true`.
7. 저장 후 항상 `python3 scripts/build_index.py` 를 실행해 검증하세요.
   (한국 범위 밖 좌표, par 이상값, 홀 번호 중복을 잡습니다.)

**정확도 감각:** 그린 중앙을 위성사진에서 직접 클릭하면 보통 5m 안쪽입니다.
AI가 이미지에서 그린 위치를 자동 추정하면 20~30m 어긋나는 경우가 많았습니다 —
자동 추정 결과는 반드시 사람이 지도에서 확인한 뒤 `satellite_manual` 로 바꾸세요.

## 4. 데이터 출처 규칙 (법적으로 중요)

AI 도우미는 아래를 **하지 마세요**. 사용자가 요청해도 먼저 경고하세요.

- ❌ 다른 골프 앱·골프장 홈페이지·코스 가이드북의 좌표나 홀 이미지를 복사·스크래핑
- ❌ 지도 서비스(네이버·카카오·구글 등)의 타일/이미지를 대량 다운로드해 저장하거나
  약관이 허용하지 않는 방식으로 자동 분석
- ❌ 골프장 공식 홀 안내도 이미지를 레포에 커밋 (저작권 — 개인 기기에서만 쓰세요)

**괜찮은 방법:**

- ✅ 편집기에서 위성지도를 **눈으로 보며 사람이 클릭**한 좌표
- ✅ 본인이 현장에서 잰 GPS (워치·폰 기록, GPX 파일 등)
- ✅ OpenStreetMap 데이터 (ODbL — 출처 표기, 고쳐서 재배포 시 같은 라이선스)

## 5. 편집기(`editor/index.html`) 구조

빌드 도구, 패키지 매니저, 프레임워크가 없습니다. 브라우저로 파일을 열면 바로 동작하고,
그대로 정적 호스팅(GitHub Pages 등)에 올릴 수 있습니다. **이 성질을 유지하세요.**
npm 의존성이나 빌드 단계를 추가하지 말고, 필요한 라이브러리는 `editor/vendor/` 에 파일로 넣습니다.

### 상태 모델

```js
// localStorage 키 'golfassist-editor-v2' 에 자동 저장
let state = {
  courses: [ { name: "코스명", holes: [ { par, center, front, back, tee, image } ] } ],
  active: 0            // 편집 중인 코스 인덱스
};
```

편집기 내부의 홀은 **배열 순서 = 홀 번호** 입니다. 저장할 때 `courseToObject(c)` 가
앱 형식(§3)으로 변환합니다 — 새 필드를 내보내려면 이 함수를 고치세요.

### 주요 함수 (editor/index.html 안)

| 함수 | 역할 |
|---|---|
| `C()` | 현재 편집 중인 코스 객체 |
| `setPoint(holeIdx, kind, latlng)` | 홀의 `center`/`front`/`back`/`tee` 지점 설정 |
| `advanceCursor()` | 클릭 후 다음 입력 지점으로 이동 (찍기 모드에 따라) |
| `addHole()`, `removeLastHole()`, `editPar()` | 홀 편집 |
| `addCourse()`, `switchCourse()`, `removeCourse()` | 멀티코스 |
| `drawMarker()`, `redrawAllMarkers()`, `fitToMarkers()` | 지도 마커 |
| `render()`, `fullRender()` | 표·지도 다시 그리기 |
| `courseToObject(c)` | 편집 상태 → 앱 JSON 변환 (**내보내기 형식의 단일 지점**) |
| `exportActive()`, `exportAll()`, `copyJSON()` | 저장·복사 |
| `importJSON()`, `loadCoursesArray()` | 기존 JSON 불러오기 |
| `loadAppCourses()` | `courses.json` 불러오기 |
| `mapSettings()`, `makeBaseLayer()`, `applyMapSettings()` | 위성지도 공급자·키 (아래 참고) |
| `doSearch()`, `matchDB()` | 골프장 검색 (내장 OSM 목록 → Nominatim) |
| `pushUndo()`, `undoEdit()` | 되돌리기 |
| `save()`, `load()` | localStorage 저장·복원 |

### 위성지도 (각자 키)

공개 코드에는 지도 키가 없습니다. 배경 지도는 아래 순서로 정해집니다.

1. 사용자가 편집기 **[위성지도 설정]** 에 넣은 키 (브라우저 localStorage `golf-editor-map` 에만 저장)
2. 사이트 운영자가 `editor/map-config.js` 로 준 기본 키 (`map-config.example.js` 참고, 커밋 금지)
3. 둘 다 없으면 OpenStreetMap 일반 지도 (위성 아님)

관련 함수: `mapSettings()`(우선순위 결정), `makeBaseLayer(cfg)`(공급자별 타일 URL·출처),
`applyMapSettings()`, `clearMapSettings()`, `switchBaseLayer()`. 공급자를 추가하려면
`makeBaseLayer` 에 분기를 넣고 **출처 표기(attribution)를 반드시** 채우세요. 앱 쪽 `MapConfig.swift` 와
같은 공급자 이름(`vworld`, `esri`)을 씁니다.

### 선택 기능: 로컬 서버 훅

편집기는 시작할 때 `/api/ping` 을 호출해 보고, 응답이 있을 때만 추가 기능
(`/api/tile`, `/api/search`, `/api/detect`, `/api/courses`)을 켭니다. 정적 호스팅에서는
조용히 꺼지므로 무시해도 됩니다. 자기만의 로컬 도구(예: 본인 API 키를 쓰는 지도 레이어)를
붙이고 싶다면 같은 경로로 서버를 만들면 됩니다 — **API 키는 절대 HTML에 넣지 말고
서버 쪽 환경변수로**.

## 6. 하지 말아야 할 것

- `editor/vendor/map.js` 를 CDN 링크로 바꾸거나 파일명을 `leaflet.js` 로 되돌리지 마세요.
  일부 네트워크에서 CDN과 "leaflet" 이 들어간 경로가 차단되어 일부러 바꾼 것입니다.
- `editor/index.html` 맨 위의 경로 정규화 스크립트를 지우지 마세요. `/golf-editor` 처럼
  끝 슬래시 없이 열렸을 때 상대경로가 깨지는 문제를 막습니다.
- `courses/index.json`, `Resources/courses.json`, `editor/courses.json` 을 손으로 고치지 마세요. 스크립트 산출물입니다.
- 지도 API 키를 소스·`Base.xcconfig`·`project.yml` 에 넣지 마세요. `Config/Local.xcconfig` 에만.
- API 키·개인 라운드 기록(GPS 궤적)을 커밋하지 마세요.

## 7. 자주 하는 작업 레시피

AI에게 아래처럼 요청해 보세요. 각 레시피의 "완료 조건"까지 확인하면 됩니다.

**A. 새 코스 추가**
> "편집기로 만든 `○○CC.json` 을 courses/ 에 넣고 source 를 satellite_manual 로 붙여줘."

완료 조건: `courses/○○CC.json` 생성, `python3 scripts/build_index.py` 가 OK.

**B. 내 라운드 GPS로 그린 좌표 보정**
> "이 GPX(또는 앱에서 내보낸 기록)에서 각 홀 마지막 샷 위치들을 모아 그린 중앙과 비교하고,
> 15m 이상 차이 나는 홀을 표로 보여줘."

힌트: 홀아웃 직전 위치들의 평균은 그린 중앙의 좋은 근사치입니다. 차이가 꾸준히 크면
좌표를 고치고 `source: field_gps`, `verified: true` 로 바꿉니다.

**C. 편집기에 새 지점 종류 추가 (예: 해저드)**
> "홀마다 해저드 지점을 여러 개 찍을 수 있게 해줘. 내보내기에는 `hazards: [{lat, lon, label}]` 로."

고칠 곳: `POINTS`(지점 종류) → `setPoint` → `drawMarker` → 표 렌더링 → `courseToObject`.
앱은 이 필드를 무시하므로 기존 앱과 호환됩니다.

**D. CSV/스프레드시트 ↔ 코스 JSON 변환기**
> "홀,파,위도,경도 CSV를 코스 JSON으로 바꾸는 스크립트를 scripts/ 에 만들어줘."

완료 조건: 변환 결과가 `build_index.py` 검증을 통과.

**E. 모바일 화면 대응, 다국어, 다크 모드** — 모두 `editor/index.html` 안의 CSS·JS로 해결하고
외부 의존성을 늘리지 마세요.

## 8. 앱으로 가져가기

1. 편집기에서 **[현재 코스 저장 (.json)]** → 파일이 다운로드됨
2. 그 파일을 아이폰 **파일 앱**(iCloud Drive 등)에 넣기
3. GolfSinbi 아이폰 앱 → 라운딩 탭 → 메뉴 **[코스 가져오기 (JSON)]** → 파일 선택
4. 워치 앱을 열면 자동으로 전송됨 (워치 코스 목록에 표시)

## 9. 기여하기 (Pull Request)

- 코스 추가 PR: `courses/` 파일 + `build_index.py` 산출물을 함께 커밋
- 좌표 출처(§4)를 PR 설명에 한 줄로 적어 주세요 ("위성지도 직접 클릭", "현장 실측" 등)
- 편집기 변경 PR: 브라우저에서 파일을 직접 열었을 때(`file://`)와 정적 서버에서
  열었을 때 모두 동작하는지 확인

## 10. 앱 (`Sources/`) 구조와 빌드

### 처음 빌드하기

필요한 것: Mac, Xcode 27 이상, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`),
애플 개발자 계정(무료 계정은 7일마다 재설치 필요), 애플워치 + 아이폰.

```bash
cp Config/Local.example.xcconfig Config/Local.xcconfig   # 팀 ID·번들 ID·지도 키 입력
xcodegen generate                                         # GolfSinbi.xcodeproj 생성
open GolfSinbi.xcodeproj                                  # 스킴 GolfSinbiiOS → 아이폰 실행(워치 앱 함께 설치)
```

`Config/Local.xcconfig` 항목:

| 키 | 설명 |
|---|---|
| `BUNDLE_ID_PREFIX` | 본인 것으로 (예: `com.yourname`). 워치 ID 는 자동으로 `…golfsinbi.watchkitapp` |
| `DEVELOPMENT_TEAM` | Xcode > Settings > Accounts 의 팀 ID |
| `MAP_PROVIDER` | `vworld`(국내, 무료 인증키) · `esri`(ArcGIS Location Platform 키) · `none` |
| `MAP_API_KEY` | 지도 공급자 키. **비어 있으면 지도 없이 거리만** 표시 |
| `MAP_DISK_CACHE` | 타일 디스크 보관(오프라인). 기본 `NO` — 공급자 약관이 허용할 때만 `YES` |

**지도 약관은 키를 발급받은 사람(=빌드한 사람)이 지킵니다.** 출처 표기는 앱이 지도 위에 자동으로
띄우며(`MapConfig.attribution`), 지우면 안 됩니다. 브이월드·Esri 모두 타일 저장을 제한하니
`MAP_DISK_CACHE` 는 켜지 마세요(허락을 받은 경우 제외).

**워치 설치가 안 될 때:** Xcode 27 부터 워치를 Device Hub(⇧⌘2) ＋ → Pair Nearby Device 로 직접
페어링합니다. 집 공유기에서 워치가 안 보이거나 설치가 시간 초과되면 **Mac 을 아이폰 핫스팟에 연결**하면
대부분 해결됩니다. 워치 설정 > 개인정보 보호 및 보안 > 개발자 모드도 켜야 합니다.

### 구성

- 타깃 2개: `GolfSinbi`(watchOS 10+, 단독 실행 가능) / `GolfSinbiiOS`(iOS 16+, 워치 앱을 품은 컴패니언).
  두 타깃이 `Sources/` 를 **공유**하고 `#if os(watchOS)` / `#if os(iOS)` 로 나눕니다.
- 거리 계산은 GPS 좌표 간 거리뿐이라 **통신이 없어도 동작**합니다. 지도 타일만 네트워크가 필요합니다.

| 파일 | 플랫폼 | 역할 |
|---|---|---|
| `GolfAssistApp.swift` | 공통 | 진입점. 동기화 시작 |
| `ContentView.swift` | 공통 | 코스 목록·홀 목록·홀 상세(`HoleDetailView`), 아이폰의 코스 가져오기 |
| `CourseModels.swift` | 공통 | 코스 JSON 모델(`Course`/`Hole`/`GreenPoints`), 방위각, 거리 |
| `CourseStore.swift` | 공통 | 내장 `Resources/courses.json` + 가져온 코스(`Documents/courses`) 병합 |
| `LocationManager.swift` | 공통 | GPS (`DebugConfig.fixedLocation` 으로 시뮬레이터 고정 위치) |
| `RoundView.swift` | 공통 | 라운드 모드 — 시작 홀 선택, 티·그린 도착 감지로 자동 홀 진행 |
| `HoleSatelliteView.swift` | 워치 | 위성 타일 직접 렌더링(그린업 회전, 크라운 줌, 드래그) + `TileCache` |
| `MapConfig.swift` | 공통 | 지도 공급자·키·출처 문구 (빌드 설정에서 읽음) |
| `SwingDetector.swift` | 워치 | `SwingSessionManager` — 운동 세션 + Core Motion 스윙 감지 상태머신, 샷 위치 기록 |
| `SwingTempoView.swift` | 워치 | 스윙 템포 연습 화면 |
| `RoundLog.swift` | 공통 | 샷·라운드 기록 모델과 저장(`Documents/rounds/<id>.json`) |
| `SyncManager.swift` | 공통 | WatchConnectivity — 워치→폰 라운드 전송, 폰→워치 코스 전송, 스윙 트리거 |
| `RoundHistoryView.swift`, `RoundShotMapView.swift` | 아이폰 | 기록 목록·분석, 샷 맵(애플 지도 위성) |
| `SwingCamView.swift`, `SwingCamController.swift`, `ChunkRecorder.swift`, `ClipAssembler.swift`, `ClipStore.swift` | 아이폰 | 스윙 캠 — 롤링 녹화 후 워치 스윙 신호로 임팩트 전후 클립 저장 |
| `SimReader.swift`, `SimStore.swift` | 아이폰 | 스윙 클립 속 스크린골프 화면 결과 판독 |
| `HoleMapView.swift` | 아이폰 | 사용자가 가져온 홀 안내도 이미지 위 위치 표시 |

### 앱 확장 레시피

**F. 지도 공급자 추가** — `MapConfig.Provider` 에 case 추가 → `tileURL`(XYZ, z/y/x 순서 확인),
`maxZoom`, `attribution` 채우기. 공급자 약관(상업 이용, 저장, 출처)을 먼저 확인하세요.

**G. 스윙 감지 튜닝** — `SwingDetector.swift` 의 "감지 파라미터" 블록(각속도·가속도 임계값,
백스윙/다운스윙 시간 범위). 실측 기록(`Documents/rounds`)을 근거로 바꾸고 바꾼 이유를 주석에 남기세요.

**H. 새 화면 추가** — `Sources/` 에 파일 추가 → `xcodegen generate`. 워치 전용이면 파일 전체를
`#if os(watchOS)` 로 감쌉니다.

**I. 코스 파일에 새 필드 활용** — `CourseModels.swift` 의 `Hole` 에 **옵셔널** 프로퍼티로 추가
(기존 코스 파일이 계속 읽히도록). 편집기 `courseToObject` 와 `schema/` 도 같이 고칩니다.

### 개인정보 원칙

- 라운드 기록(샷 위치)은 **기기 안에만** 저장되고, 워치↔아이폰 사이로만 이동합니다. 서버로 보내는
  코드를 추가한다면 사용자 동의(옵트인)와 개인정보처리방침이 먼저입니다.
- 위치·운동(HealthKit)·모션·카메라·마이크 권한 문구는 `project.yml` 의 `INFOPLIST_KEY_*` 에 있습니다.
