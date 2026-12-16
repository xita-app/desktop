[English](README.md) | 한국어

# Xita Desktop

**XITA**의 macOS SwiftUI 클라이언트입니다. 여러 제품을 혼자 또는 작은 팀으로 운영하는 사람을 위한 **제품 진행·출시 관리 앱**입니다.

제품·할 일·마일스톤·출시·출시 준비·결정·인사이트·수익·메모를 한곳에서 관리합니다. **xita 데스크탑**은 로컬 데몬 `xitad`와 HTTP·SSE로만 통신하며 workspace 파일을 직접 읽거나 쓰지 않습니다. CLI와 데몬은 [xita-app/core](https://github.com/xita-app/core)에 있습니다.

## 미리보기

### 현황 대시보드
![XITA 현황](docs/images/xita-web-home.png)

### 제품 개요 · 제품 채팅 워크스페이스
![XITA 제품 개요](docs/images/xita-web-product.png)
![XITA 제품 채팅](docs/images/xita-web-chat.png)

### 수익 대시보드
![XITA 수익](docs/images/xita-web-revenue.png)

## 설치 (macOS, Apple Silicon)

```sh
brew tap xita-app/core https://github.com/xita-app/core
brew install --cask xita-app/core/xita    # Xita.app + xita cli + xitad 데몬
open -a Xita                              # 처음 한 번: 데몬 등록 (로그인 시 자동 실행)
xita connect                              # 사용할 LLM provider 연결
```

- **업데이트**: `xita update` (앱·CLI·데몬을 함께 바꾸고 실행 중이면 자동으로 다시 띄웁니다).
- **제거**: `brew uninstall --cask xita` (설정과 세션은 `~/.xita`에 남습니다).
- **직접 설치**: [Releases](https://github.com/xita-app/desktop/releases)에서 `Xita-macos-arm64.zip`을 받아 `/Applications`에 넣고 열어도 됩니다.

## 주요 화면

실행은 에이전트(`xita cli`)가 맡고, **xita 데스크탑**은 포트폴리오 현황·결정·작업 제어를 제공합니다.

- **현황**: 최근 7일 수익·미배포 빌드·진행 중 작업 요약, 제품 카드(종류·로컬 vs 스토어 버전·수익 추이·진행 중 작업), 한 줄 메모.
- **보고함 (플래너 인박스)**: 수익 극대화·새 제품 제안 결정과 AI 처리 보고 확인.
- **제품 화면**:
  - **개요 · 작업 · 출시 · 기록**: 버전·수익·크래시/ANR 바이탈·리뷰·미배포 커밋, 단계 보드·마일스톤, 출시 목록·출시 준비 체크, 결정·인사이트·기능·타임라인. GitHub(origin 자동 매핑)·Linear 연동 지원.
  - **제품 채팅 (`현황 | 채팅` 전환)**: 해당 제품 저장소에서 바로 에이전트 세션을 열고, 오른쪽 사이드바에서 내장 터미널(SwiftTerm)·파일 탐색기(미리보기)·Git(변경·차이·커밋)·브라우저를 함께 씁니다. 인라인 도구 승인·질문 카드를 지원합니다.
- **할 일**: 모든 제품의 할 일을 단계별로 모아 보고 실행 신호·리뷰 diff 확인과 에이전트 작업 시작을 지원합니다.
- **제안 · 기획 위저드**: 수익·기능·오류·출시 규칙 신호 및 AI 제안과 신규 제품 기획 위저드.
- **수익**: AdMob 일별 광고 수익과 Google Play 판매 보고서(직접 입력 포함)를 통화별 7·30·90일 기준으로 조회.
- **AI 사용량**: 연결된 지원 제공자별 쿼터 창, 초기화 카운트다운, 현재 페이스 소진 예상 표시.
- **문서 · 메모함**: 포트폴리오 운영 문서·기획서 열람 및 빠른 메모 관리.
- **에이전트 세션 · 별도 대화 창 (`⇧⌘A`)**: 세션 목록 조회, 스트리밍 대화, 슬래시 명령, 모델·추론 강도 선택, 지금 반영(`⌘↩`)·대기열(`⇧⌘↩`) 지원.
- **탐색·단축키**: 뒤로/앞으로(`⌘[`·`⌘]`), 커맨드 팔레트(`⌘K`), 메뉴바 빠른 작업, 새로고침(`⌘R`), 툴바 **웹에서 열기**(`xita web`).

## 앱에 포함된 CLI·데몬

`Xita.app/Contents/Helpers`에 `xita`와 `xitad`가 함께 들어 있습니다. 앱을 열면 자동으로 다음을 처리합니다.

- `xita`·`xitad`가 `PATH`에 없으면 사용자 bin 폴더에 링크합니다.
- 번들 `xitad`를 `SMAppService` LaunchAgent로 등록·관리합니다(버전이 다르면 데몬을 재시작).

데몬 주소는 설정(`⌘,`)에서 바꿀 수 있습니다(기본 `http://127.0.0.1:4317`).

## 타겟 구성

| target | 역할 |
| --- | --- |
| `XitaManage` | 관리 화면 (본 창) |
| `XitaCoreBridge` | `xitad` HTTP 클라이언트 (`/v1/ws/…`, `/v1/portfolio/…`, `/v1/providers`, `/v1/usage`) |
| `XitaAgent` | 스트리밍 대화 클라이언트·화면 (제품 채팅과 에이전트 창 공용) |
| `Xita` | 앱 진입점, 데몬 등록, 창 관리 |

## 개발

```sh
swift build
swift test                                       # 관리 화면 테스트는 ../core/target/debug/xitad 를 띄움
XITA_SNAPSHOT_WORKSPACE=<경로> swift test        # 보드 스냅샷 테스트 (선택)
XITA_E2E=1 swift test                            # 실행 중인 데몬 대상 E2E 테스트 (XITA_DAEMON)
scripts/bundle.sh                                # dist/Xita.app 생성 (../core/target/release 또는 XITA_CORE_BIN)
scripts/bundle.sh --install                      # /Applications/Xita.app 설치
scripts/icon.sh                                  # Resources/AppIcon.svg → AppIcon.icns 생성
```

서명 인증서는 `XITA_SIGN_IDENTITY`(미지정 시 ad-hoc), 공증은 `XITA_NOTARY_PROFILE`로 지정합니다. 릴리스는 `core` 릴리스 후 `scripts/release.sh`(베타) 또는 `scripts/release.sh --stable`로 로컬 빌드·서명·공증·업로드합니다.

## 라이선스

[MIT](LICENSE)
