#!/bin/bash
# 로컬에서 Xita.app 을 빌드·서명해 GitHub Release 로 올린다 (CI 러너는 쓰지 않는다).
#
#   scripts/release.sh           베타 v<VERSION>-beta.<N> (prerelease. N = 이 버전의 마지막 베타 + 1)
#   scripts/release.sh --stable  안정 v<VERSION> (Latest). 그 뒤에는 VERSION 을 올려야 다음 베타가 나간다.
#
# 받는 쪽: `xita update`, brew cask(xita-app/core). 서명은 XITA_SIGN_IDENTITY 인증서(기본 "Xita Local").
# 앱에는 xita-app/core 의 같은 채널 가장 새 릴리스(xita·xitad)를 넣는다. core 를 고쳤으면 core 를 먼저 릴리스한다.
set -euo pipefail

REPO="xita-app/desktop"
ASSET="Xita-macos-arm64.zip"
IDENTITY="${XITA_SIGN_IDENTITY:-Xita Local}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
die() { echo "✗ $*" >&2; exit 1; }

[[ -z "$(git status --porcelain)" ]] || die "커밋하지 않은 변경이 있다"
git fetch -q origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "HEAD 가 origin/main 과 다르다 (push 먼저)"
IDS="$(security find-identity -p codesigning)"
[[ "$IDS" == *"\"$IDENTITY\""* ]] || die "서명 인증서 '$IDENTITY' 가 없다"

# 공증 자격 증명 먼저 확인 (2026-11-13)
# 변경 전 정책: 공증 프로필은 테스트·빌드·서명(5분 넘게)을 다 마친 뒤 공증할 때 처음 썼다. 프로필이 없으면 그때서야 멈췄다.
# 변경 후 정책: Developer ID 로 서명하면(=공증할 것이면) 맨 앞에서 `notarytool history` 로 프로필을 한 번 써 본다.
#   키체인에 없거나 앱 암호가 만료됐거나 네트워크가 안 되면 아무것도 하기 전에 멈춘다.
# 변경 이유: 키체인의 공증 프로필이 다른 앱에 지워진 적이 있다(11-13 두 번) — 마지막에야 알아 반쪽 릴리스가 됐다 (소유자 2026-11-13).
# 영향 범위: Developer ID 서명 릴리스의 시작 확인만. 공증 자체는 그대로.
# 공증 프로필 이름은 기본값 없이 XITA_NOTARY_PROFILE 로 받는다 (2026-11-15, 공개 준비 — 기기마다 다른 키체인 이름을 저장소에 두지 않는다)
PROFILE="${XITA_NOTARY_PROFILE:-}"
if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
	[[ -n "$PROFILE" ]] || die "공증 프로필 이름이 없다: XITA_NOTARY_PROFILE=<xcrun notarytool store-credentials 로 저장한 이름> 을 정한다"
	xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 ||
		die "공증 프로필 '$PROFILE' 을 쓸 수 없다 (키체인에 없거나, 앱 암호가 만료됐거나, 네트워크가 안 된다). xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <팀 ID> 로 다시 저장한다"
fi

VERSION="$(tr -d '[:space:]' < VERSION)"
if gh release view "v$VERSION" --repo "$REPO" >/dev/null 2>&1; then
	die "v$VERSION 은 이미 안정 릴리스다. VERSION 을 올린다"
fi
if [[ "${1:-}" == "--stable" ]]; then
	RELEASE="$VERSION"
else
	LAST="$(gh release list --repo "$REPO" --limit 100 --json tagName --jq '.[].tagName' |
		sed -n "s/^v${VERSION//./\\.}-beta\.\([0-9]*\)$/\1/p" | sort -n | tail -1)"
	RELEASE="$VERSION-beta.$((${LAST:-0} + 1))"
fi
TAG="v$RELEASE"
SHA="$(git rev-parse HEAD)"
echo "› $TAG ($(git log -1 --format='%h %s'))"

# core: 베타는 가장 새 릴리스(안정 포함), 안정은 안정 릴리스만
CORE_TAG="$(gh release list --repo xita-app/core --limit 100 --json tagName,isDraft,isPrerelease \
	--jq ".[] | select(.isDraft | not) | select($([[ "${1:-}" == "--stable" ]] && echo '.isPrerelease | not' || echo 'true')) | .tagName" |
	grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?$' |
	awk -F'[v.-]' '{ b = ($6 == "" ? 999999 : $6); printf "%09d%09d%09d%09d %s\n", $2, $3, $4, b, $0 }' |
	sort | tail -1 | cut -d' ' -f2)"
[[ -n "$CORE_TAG" ]] || die "xita-app/core 릴리스가 없다"
CORE="$(mktemp -d)"
trap 'rm -rf "$CORE"' EXIT
gh release download "$CORE_TAG" --repo xita-app/core --pattern 'xita-macos-arm64.tar.gz*' --dir "$CORE"
(cd "$CORE" && shasum -a 256 -c xita-macos-arm64.tar.gz.sha256 >/dev/null && tar -xzf xita-macos-arm64.tar.gz)
echo "› core $CORE_TAG"

# 같은 소스가 이미 통과했으면 건너뛴다 (2026-12-28, test.sh 주석)
scripts/test.sh
XITA_RELEASE="$RELEASE" XITA_CORE_RELEASE="${CORE_TAG#v}" XITA_CORE_BIN="$CORE" scripts/bundle.sh
SIG="$(codesign -dvv dist/Xita.app 2>&1)"
[[ "$SIG" == *"Authority=$IDENTITY"* ]] || die "서명 확인 실패"
rm -f "dist/$ASSET" "dist/$ASSET.sha256"
ditto -c -k --keepParent dist/Xita.app "dist/$ASSET"

# 공증 (Developer ID 로 서명했을 때만) — 승인되면 앱에 스테이플하고 다시 묶는다
# 프로필: XITA_NOTARY_PROFILE (`xcrun notarytool store-credentials` 로 저장한 이름, 기본값 없음)
# 판정은 위에서 받아 둔 $SIG 로: codesign | grep -q 는 grep 이 매치되자마자 파이프를 닫아 codesign 이
# SIGPIPE 로 죽고, set -o pipefail 이 이것을 실패로 돌려버린다 (2026-11-12 beta.3 에서 실제로 건너뛴 원인).
# PROFILE 은 맨 앞에서 정하고 미리 확인했다
if [[ "$SIG" == *"Authority=Developer ID Application:"* ]]; then
	echo "› 공증 (profile: $PROFILE)"
	xcrun notarytool submit "dist/$ASSET" --keychain-profile "$PROFILE" --wait
	xcrun stapler staple dist/Xita.app
	xcrun stapler validate dist/Xita.app
	ditto -c -k --keepParent dist/Xita.app "dist/$ASSET"
else
	echo "! Developer ID 서명이 아니어서 공증을 건너뛴다"
fi
(cd dist && shasum -a 256 "$ASSET" > "$ASSET.sha256")

# 릴리스 노트: 설치 방법(scripts/install.md, 두 저장소 같은 내용) + 커밋
NOTES="$(cat scripts/install.md)

commit ${SHA:0:7}: $(git log -1 --format=%s) (core $CORE_TAG)"
if [[ "${1:-}" == "--stable" ]]; then
	gh release create "$TAG" "dist/$ASSET" "dist/$ASSET.sha256" --repo "$REPO" --target "$SHA" \
		--title "$TAG" --notes "$NOTES" --generate-notes --latest
else
	gh release create "$TAG" "dist/$ASSET" "dist/$ASSET.sha256" --repo "$REPO" --target "$SHA" \
		--title "$TAG" --notes "$NOTES" --prerelease --latest=false
fi
echo "✓ $TAG"
