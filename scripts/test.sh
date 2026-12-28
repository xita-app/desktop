#!/bin/bash
# 전체 시험을 돌리고 통과한 소스의 지문을 남긴다. 같은 소스가 하루 안에 이미 통과했으면 건너뛴다.
#
#   scripts/test.sh           필요할 때만 돌린다 (release.sh 가 부른다)
#   scripts/test.sh --force   늘 돌린다
#
# 변경 전 정책: release.sh 가 늘 시험을 새로 돌렸다(6분쯤). 커밋 전에 같은 소스로 통과했어도 한 번 더 기다렸다.
# 변경 후 정책: 지문은 이 저장소와 ../core 의 작업 트리 내용(커밋 안 한 것 포함), swift 버전이다. 화면 시험이 ../core 의 디버그 데몬을
#   띄우므로 core 가 바뀌어도 다시 돌리고, 돌리기 전에 그 데몬을 지금 소스로 빌드한다. 하루가 지나면 다시 돌린다.
# 변경 이유: 릴리스 시간을 줄인다 (사용자 요청 2026-12-28).
# 영향 범위: release.sh 의 시험 단계. 시험 내용은 그대로다.
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"

CORE="$PWD/../core"
STAMP="$(git rev-parse --absolute-git-dir)/xita-tested"
tree_of() {
	local index tree
	index="$(mktemp)"
	cp "$(git -C "$1" rev-parse --absolute-git-dir)/index" "$index"
	GIT_INDEX_FILE="$index" git -C "$1" add -A
	tree="$(GIT_INDEX_FILE="$index" git -C "$1" write-tree)"
	rm -f "$index"
	echo "$tree"
}
fingerprint() {
	local core=none
	[[ -e "$CORE/.git" ]] && core="$(tree_of "$CORE")"
	echo "$(tree_of .) $core $(swift --version 2>/dev/null | head -1)"
}

KEY="$(fingerprint)"
if [[ "${1:-}" != "--force" && -n "$(find "$STAMP" -mmin -1440 2>/dev/null)" && "$(cat "$STAMP")" == "$KEY" ]]; then
	echo "› 앱 시험 건너뜀: 같은 소스가 이미 통과했다"
	exit 0
fi
[[ -e "$CORE/Cargo.toml" ]] && (cd "$CORE" && cargo build --locked --quiet -p xita-daemon)
swift test
if [[ "$(fingerprint)" == "$KEY" ]]; then
	echo "$KEY" >"$STAMP"
else
	echo "! 시험하는 동안 소스가 바뀌어 통과 기록을 남기지 않는다" >&2
fi
echo "✓ 앱 시험"
