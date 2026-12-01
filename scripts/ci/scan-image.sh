#!/usr/bin/env bash
# G2 게이트: 빌드된 이미지 검사 + 증명 자료 생성. 로컬과 CI(main) 모두 사용.
#   사용법: scan-image.sh <image@sha256:digest>
#   환경변수:
#     TOOL_NET           도구 컨테이너가 붙을 docker 네트워크 (로컬 kind 레지스트리용)
#     REGISTRY_INSECURE  true 면 자체 서명 인증서 레지스트리 허용 (로컬 전용)
#     REGISTRY_USERNAME / REGISTRY_PASSWORD  비공개 레지스트리 인증 (CI)
# 결과물:
#   .out/sbom.cdx.json     CycloneDX SBOM      → cosign attest --type cyclonedx
#   .out/vuln.cosign.json  취약점 스캔 결과    → cosign attest --type vuln
source "$(dirname "$0")/../lib.sh"

IMAGE="${1:?image@sha256:digest 를 넘겨 주세요}"
[[ "$IMAGE" == *@sha256:* ]] || fail "digest 로 고정된 이미지 참조만 허용합니다: $IMAGE"

net=()
[[ -n "${TOOL_NET:-}" ]] && net=(--net="$TOOL_NET")

trivy_env=(-e TRIVY_USERNAME="${REGISTRY_USERNAME:-}" -e TRIVY_PASSWORD="${REGISTRY_PASSWORD:-}")
syft_env=(-e SYFT_REGISTRY_AUTH_USERNAME="${REGISTRY_USERNAME:-}" -e SYFT_REGISTRY_AUTH_PASSWORD="${REGISTRY_PASSWORD:-}")
if [[ "${REGISTRY_INSECURE:-false}" == true ]]; then
  trivy_env+=(-e TRIVY_INSECURE=true)
  syft_env+=(-e SYFT_REGISTRY_INSECURE_SKIP_TLS_VERIFY=true)
fi

log "1/3 SBOM 생성 (syft → CycloneDX)"
run_tool "${net[@]}" "${syft_env[@]}" "$SYFT_IMG" scan "registry:$IMAGE" \
  -o cyclonedx-json=/out/sbom.cdx.json -q
ok "SBOM: .out/sbom.cdx.json"

log "2/3 취약점 증명 자료 생성 (trivy → cosign-vuln)"
run_tool "${net[@]}" "${trivy_env[@]}" "$TRIVY_IMG" image --quiet \
  --format cosign-vuln --output /out/vuln.cosign.json "$IMAGE"
ok "취약점 결과: .out/vuln.cosign.json"

log "3/3 게이트: 수정 가능한 CRITICAL 0건 (HIGH 는 보고만)"
run_tool "${net[@]}" "${trivy_env[@]}" "$TRIVY_IMG" image --quiet \
  --severity HIGH,CRITICAL --ignore-unfixed --ignorefile /src/.trivyignore.yaml \
  --exit-code 0 "$IMAGE"
run_tool "${net[@]}" "${trivy_env[@]}" "$TRIVY_IMG" image --quiet \
  --severity CRITICAL --ignore-unfixed --ignorefile /src/.trivyignore.yaml \
  --exit-code 1 --format table "$IMAGE" >/dev/null \
  || fail "수정 가능한 CRITICAL 취약점이 있어 차단합니다"
ok "G2 이미지 게이트 통과"
