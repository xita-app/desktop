# Xita desktop

제품 컨셉·저장소 구성·고치는 순서·알려진 한계는 `../core/AGENTS.md` 를 먼저 읽는다. 여기는 xita 데스크탑에만 해당하는 것만 적는다.

- **본 창은 관리 화면(`Sources/XitaManage`)이다.** 옛 xita 저장소의 macOS 앱을 옮겨 왔다. 홈·목록은 관리 화면이고 채팅 중심으로 바꾸지 않는다.
- **채팅은 제품 화면 안에 있다.** 제품 화면 위 '현황 | 채팅' 전환, 채팅은 그 제품 저장소(모노레포면 맨 위 폴더)에서 연 xitad 세션이고, 오른쪽 사이드바에 터미널(SwiftTerm)·탐색기·Git·브라우저(`Views/ProductWorkspace.swift`). 대화 로직·화면은 `Sources/XitaAgent`(ChatSession·ChatView)에 있고 "에이전트" 메뉴의 별도 창도 같은 것을 쓴다.
- **데이터는 xitad 로만.** 관리 화면은 `XitaBridge`(`Sources/XitaCoreBridge/Bridge.swift`)로 `/v1/ws/…` 를 부른다. 함수 이름·응답 모양은 옛 Rust FFI 와 같다. workspace 파일을 앱이 직접 읽거나 쓰지 않는다. 예외는 사용자가 고른 폴더에 handoff 파일을 놓고 git·에이전트 명령을 띄우는 "에이전트에게 전달"뿐이다.
- **API 를 바꾸면 양쪽을 같이.** 데몬 쪽은 `../core/crates/xita-daemon/src/ws.rs`, 연산은 `../core/crates/xita-ws/src/calls.rs`.
- **검증:** `swift build` · `swift test`. 관리 화면 테스트(`Tests/XitaManageTests`)는 테스트마다 빈 workspace 로 `../core/target/debug/xitad` 를 띄운다(없으면 건너뜀). 스냅샷 테스트는 `XITA_SNAPSHOT_WORKSPACE` 로 준 workspace 의 사본을 쓴다(없으면 건너뜀).
- **화면 확인:** `.build/debug/Xita -daemonURL http://127.0.0.1:<디버그 데몬 포트>` 를 `XITA_HOME=<임시>` 로 띄운다. 스크린샷은 Xita 창만 찍는다(`screencapture -l <창 번호>`). 전체 화면은 찍지 않는다.
- 사용자에게 보이는 문구에 사양 번호(§)나 `.xita` 같은 파일 경로를 넣지 않는다(`testUserVisibleStringsHaveNoDevJargon`).
