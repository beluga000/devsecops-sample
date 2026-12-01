#!/usr/bin/env bash
# 로컬 시연 환경 정리 (클러스터, 레지스트리). 서명 키와 산출물(.out)은 남긴다.
source "$(dirname "$0")/../lib.sh"
KIND="$TOOLS_DIR/kind"; [[ -x "$KIND.exe" ]] && KIND="$KIND.exe"
"$KIND" delete cluster --name devsecops || true
docker rm -f kind-registry >/dev/null 2>&1 || true
ok "정리 완료 (.out 폴더는 필요하면 직접 삭제)"
