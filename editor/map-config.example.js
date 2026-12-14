// 사이트 운영자용 위성지도 기본 키 — map-config.js 로 복사해 편집기(index.html) 옆에 두면
// 방문자가 키를 입력하지 않아도 위성지도가 보입니다. map-config.js 는 커밋하지 마세요.
// 브이월드 "웹사이트" 유형 키는 발급 시 등록한 도메인에서만 동작하며, domain 에 그 주소를 적습니다.
window.MAP_CONFIG = {
  provider: "vworld",          // "vworld" | "esri"
  key: "여기에-발급받은-키",
  domain: "https://example.com"
};
