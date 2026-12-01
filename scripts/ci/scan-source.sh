#!/usr/bin/env bash
# G1 게이트: 소스 단계 보안 검사. 로컬과 CI(PR) 모두 이 스크립트를 실행한다.
#   1) Secret 스캔 (gitleaks, 전체 커밋 이력)
#   2) 단위 테스트
#   3) SAST (golangci-lint + gosec)
#   4) SCA / Secret / IaC 설정 스캔 (trivy fs)
#   5) 정책 테스트 (kyverno CLI: 정책 단위 테스트 + 실제 배포 매니페스트 검사)
#   6) 파이프라인 자체 보안 (actionlint + zizmor: 워크플로 권한, 고정, 주입 검사)
source "$(dirname "$0")/../lib.sh"
cd "$ROOT_DIR"

# CI 는 GITLEAKS_MODE=git 으로 전체 커밋 이력을, 로컬은 작업 트리(dir)를 검사한다.
GITLEAKS_MODE="${GITLEAKS_MODE:-dir}"
log "1/6 Secret 스캔 (gitleaks, $GITLEAKS_MODE 모드)"
run_tool \
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
  "$GITLEAKS_IMG" "$GITLEAKS_MODE" --no-banner --redact --config /src/.gitleaks.toml \
  --report-format sarif --report-path /out/gitleaks.sarif /src
ok "비밀 정보 없음"

log "2/6 단위 테스트"
if command -v go >/dev/null; then
  go test ./...
else
  run_tool "golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280" go test ./...
fi
ok "테스트 통과"

log "3/6 SAST (golangci-lint + gosec)"
run_tool "$GOLANGCI_IMG" golangci-lint run --timeout 5m ./...
ok "SAST 통과"

log "4/6 SCA / Secret / IaC 스캔 (trivy fs)"
run_tool "$TRIVY_IMG" fs --config /src/trivy-source.yaml \
  --scanners vuln,secret,misconfig --quiet /src
ok "trivy fs 통과 (HIGH 이상, 수정 가능 취약점 0건)"

log "5/6 정책 테스트 (kyverno CLI)"
run_tool "$KYVERNO_CLI_IMG" test /src/policy/kyverno/tests
for overlay in local staging; do
  kubectl kustomize "deploy/overlays/$overlay" > "$OUT_DIR/rendered-$overlay.yaml"
  run_tool "$KYVERNO_CLI_IMG" apply /src/policy/kyverno/common \
    --resource "/out/rendered-$overlay.yaml" \
    --values-file /src/policy/kyverno/tests/values.yaml \
    --remove-color
done
ok "정책 테스트 통과"

log "6/6 파이프라인 보안 (actionlint + zizmor)"
run_tool "$ACTIONLINT_IMG" -no-color
run_tool "$ZIZMOR_IMG" --offline --no-progress --min-severity low .github/workflows
ok "워크플로 검사 통과"

ok "G1 소스 게이트 전체 통과"
