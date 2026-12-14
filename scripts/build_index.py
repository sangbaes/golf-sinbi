#!/usr/bin/env python3
"""courses/*.json 을 검증하고 묶음·목록 파일을 만든다.

사용: python3 scripts/build_index.py
- Resources/courses.json : 앱에 기본 내장되는 코스 묶음 (배열)
- editor/courses.json    : 편집기 [앱 코스 불러오기]가 읽는 같은 묶음
- courses/index.json     : 홈페이지·AI 도구용 목록 (파일명, 홀 수, 티 좌표 수, 중심 좌표)
"""
import json, pathlib, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
COURSES = ROOT / "courses"

def validate(c, fn):
    errs = []
    if not isinstance(c.get("name"), str) or not c["name"].strip():
        errs.append("name 누락")
    holes = c.get("holes") or []
    if not holes:
        errs.append("holes 비어 있음")
    nums = [h.get("number") for h in holes]
    if len(nums) != len(set(nums)):
        errs.append("홀 번호 중복")
    for h in holes:
        g = (h.get("green") or {}).get("center")
        if not g:
            errs.append(f"{h.get('number')}번홀 green.center 누락"); continue
        for p in [g, (h["green"].get("front")), (h["green"].get("back")), h.get("tee")]:
            if p and not (33 <= p["lat"] <= 39 and 124 <= p["lon"] <= 132):
                errs.append(f"{h.get('number')}번홀 좌표가 한국 범위 밖: {p}")
        if not 3 <= int(h.get("par", 0)) <= 6:
            errs.append(f"{h.get('number')}번홀 par 이상: {h.get('par')}")
    return [f"{fn}: {e}" for e in errs]

def main():
    all_courses, index, errors = [], [], []
    for f in sorted(COURSES.glob("*.json")):
        if f.name == "index.json":
            continue
        data = json.loads(f.read_text(encoding="utf-8"))
        items = data if isinstance(data, list) else [data]
        for c in items:
            errors += validate(c, f.name)
            centers = [h["green"]["center"] for h in c.get("holes", []) if h.get("green", {}).get("center")]
            index.append({
                "name": c.get("name"),
                "file": f"courses/{f.name}",
                "holes": len(c.get("holes", [])),
                "tees": sum(1 for h in c.get("holes", []) if h.get("tee")),
                "center": {
                    "lat": round(sum(p["lat"] for p in centers) / len(centers), 6),
                    "lon": round(sum(p["lon"] for p in centers) / len(centers), 6),
                } if centers else None,
                "source": c.get("source"),
            })
            all_courses.append(c)
    if errors:
        print("\n".join(errors)); sys.exit(1)
    bundle = json.dumps(all_courses, ensure_ascii=False, indent=2)
    for out in (ROOT / "Resources" / "courses.json", ROOT / "editor" / "courses.json"):
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(bundle, encoding="utf-8")
    (COURSES / "index.json").write_text(json.dumps(index, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"OK: {len(all_courses)}개 코스")

if __name__ == "__main__":
    main()
