English | [한국어](README.ko.md)

# Xita Desktop

The macOS SwiftUI client for **XITA** — a **product progress and release management app** for solo builders and small teams running multiple products.

Manage products, work items, milestones, releases, launch readiness, decisions, insights, revenue, and notes in one place. **xita desktop** talks exclusively to the local `xitad` daemon over HTTP/SSE and never reads or writes workspace files directly. The CLI and daemon live in [xita-app/core](https://github.com/xita-app/core).

## Screenshots

### Portfolio Overview
![XITA Overview](docs/images/xita-web-home.png)

### Product Detail & Workspace Chat
![XITA Product Detail](docs/images/xita-web-product.png)
![XITA Product Chat](docs/images/xita-web-chat.png)

### Revenue Dashboard
![XITA Revenue](docs/images/xita-web-revenue.png)

## Install (macOS, Apple Silicon)

```sh
brew tap xita-app/core https://github.com/xita-app/core
brew install --cask xita-app/core/xita    # Xita.app + xita cli + xitad daemon
open -a Xita                              # first launch: registers the background daemon
xita connect                              # connect an LLM provider
```

- **Update**: `xita update` (updates Xita.app, `xita`, and `xitad` together, and relaunches the app if running).
- **Uninstall**: `brew uninstall --cask xita` (config and sessions remain in `~/.xita`).
- **Manual install**: download `Xita-macos-arm64.zip` from [Releases](https://github.com/xita-app/desktop/releases), move `Xita.app` to `/Applications`, and open it.

## Features

Agents (`xita cli`) do the execution work; **xita desktop** gives you the portfolio overview, decisions, and workspace controls.

- **Overview (Home)**: 7-day revenue, unreleased builds, active work, product cards (platform, local vs. store version, revenue trend, active tasks), and quick memos.
- **Desk (Planner Inbox)**: Review revenue/new-product proposals, make decisions, and inspect AI processing reports.
- **Product Workspace**:
  - **Overview / Work / Releases / Records**: Version, revenue, crash/ANR vitals, reviews, unreleased commits, work board, milestones, launch readiness checklist, decisions, insights, capabilities, and timeline. Integrates with GitHub (auto-mapped from git origin) and Linear.
  - **Product Chat (`Overview | Chat` toggle)**: Opens an agent session directly in the product repository, paired with a right sidebar featuring a built-in terminal (SwiftTerm), file explorer with preview, Git diff/commit panel, and embedded browser. Supports inline approval and question cards.
- **Work**: Cross-product work board grouped by stage with run-status signals, review diffs, and one-click agent handoff.
- **Advice & Planning Wizard**: Rule-based signals + AI suggestions for revenue, features, crashes, and releases, plus a guided new-product planning wizard.
- **Revenue**: AdMob daily revenue and Google Play sales reports (plus manual sales), grouped by currency over 7/30/90-day windows.
- **AI Usage**: Live quota windows, reset countdowns, and burn-rate projections across supported connected LLM providers.
- **Docs & Memo Inbox**: Browse portfolio runbooks/specs and manage quick notes.
- **Agent Sessions & Dedicated Chat Window (`⇧⌘A`)**: Browse active/past sessions and chat with streaming output, slash commands, model/effort pickers, and steer/queue (`⌘↩` / `⇧⌘↩`).
- **Navigation & Shortcuts**: Back/forward history (`⌘[` / `⌘]`), command palette (`⌘K`), menu bar quick actions, refresh (`⌘R`), and one-click **Open in Web** (`xita web`).

## Bundled CLI & Daemon

`Xita.app/Contents/Helpers` bundles both `xita` and `xitad`. On launch, the app:

- Links `xita` and `xitad` into your user bin folder if not already on `PATH`.
- Registers and manages the bundled `xitad` LaunchAgent via `SMAppService` (or restarts an existing daemon if versions differ).

The daemon URL can be changed in Settings (`⌘,`, default `http://127.0.0.1:4317`).

## Targets

| Target | Role |
| --- | --- |
| `XitaManage` | Main management UI |
| `XitaCoreBridge` | HTTP client for `xitad` (`/v1/ws/…`, `/v1/portfolio/…`, `/v1/providers`, `/v1/usage`) |
| `XitaAgent` | Streaming chat client and view (shared by product chat and the Agent window) |
| `Xita` | App entry point, daemon registration, and window coordination |

## Development

```sh
swift build
swift test                                       # XitaManageTests spawns ../core/target/debug/xitad
XITA_SNAPSHOT_WORKSPACE=<path> swift test        # optional board snapshot tests
XITA_E2E=1 swift test                            # optional live-daemon E2E test (XITA_DAEMON)
scripts/bundle.sh                                # build dist/Xita.app (uses ../core/target/release or XITA_CORE_BIN)
scripts/bundle.sh --install                      # install to /Applications/Xita.app
scripts/icon.sh                                  # regenerate AppIcon.icns from Resources/AppIcon.svg
```

Set `XITA_SIGN_IDENTITY` for code signing (defaults to ad-hoc) and `XITA_NOTARY_PROFILE` for macOS notarization. Releases are built and uploaded locally via `scripts/release.sh` (beta) or `scripts/release.sh --stable` after releasing `core`.

## License

[MIT](LICENSE)
