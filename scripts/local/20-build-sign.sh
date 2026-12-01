#!/usr/bin/env bash
# 로컬 CI 재현: 빌드 → 푸시 → G2 이미지 게이트 → 서명/증명 → 매니페스트 digest 갱신
# CI 에서는 keyless(OIDC) 서명을 쓰지만, 로컬은 인터넷 신원이 없으므로 키 기반으로 서명한다.
source "$(dirname "$0")/../lib.sh"
cd "$ROOT_DIR"

REPO=devsecops-sample
VERSION="${VERSION:-$(git rev-parse --short HEAD 2>/dev/null || echo dev)}"
export COSIGN_PASSWORD="${COSIGN_PASSWORD:-}"   # 시연용 빈 암호. 운영은 KMS/keyless 사용

cosign() {
  run_tool --net=kind -e COSIGN_PASSWORD "$COSIGN_IMG" "$@" \
    --allow-http-registry --allow-insecure-registry
}

# 1) 로컬 서명 키
if [[ ! -f "$OUT_DIR/cosign.key" ]]; then
  log "cosign 키 쌍 생성 (.out/cosign.key, .out/cosign.pub)"
  run_tool -e COSIGN_PASSWORD -w /out "$COSIGN_IMG" generate-key-pair >/dev/null
fi
# 투명성 로그(Rekor)/TSA 를 쓰지 않는 오프라인 signing config (폐쇄망 + 키 서명 방식)
if [[ ! -f "$OUT_DIR/signing-config.offline.json" ]]; then
  run_tool "$COSIGN_IMG" signing-config create --out /out/signing-config.offline.json >/dev/null
fi

# 2) 빌드 & 푸시
log "이미지 빌드 (VERSION=$VERSION)"
docker build -q --build-arg VERSION="$VERSION" -t "localhost:5001/$REPO:$VERSION" . >/dev/null
docker push -q "localhost:5001/$REPO:$VERSION" >/dev/null
DIGEST="$(docker inspect --format '{{index .RepoDigests 0}}' "localhost:5001/$REPO:$VERSION")"
DIGEST="${DIGEST##*@}"
IMAGE="kind-registry:5000/$REPO@$DIGEST"
echo "$IMAGE" > "$OUT_DIR/image.txt"
ok "푸시 완료: $IMAGE"

# 3) G2 게이트 (SBOM, 취약점)
TOOL_NET=kind REGISTRY_INSECURE=true bash scripts/ci/scan-image.sh "$IMAGE"

# 4) 서명 & 증명 (게이트를 통과한 digest 에만)
log "서명 및 증명 첨부"
cosign sign --yes --key /out/cosign.key --signing-config /out/signing-config.offline.json "$IMAGE"
cosign attest --yes --key /out/cosign.key --signing-config /out/signing-config.offline.json \
  --type cyclonedx --predicate /out/sbom.cdx.json "$IMAGE"
cosign attest --yes --key /out/cosign.key --signing-config /out/signing-config.offline.json \
  --type vuln --predicate /out/vuln.cosign.json "$IMAGE"
ok "서명 + SBOM 증명 + 취약점 증명 완료"

# 5) 검증 (배포 전 자체 확인)
log "서명 검증 (cosign verify)"
cosign verify --key /out/cosign.pub --insecure-ignore-tlog=true "$IMAGE" >/dev/null
ok "서명 검증 성공"

# 6) GitOps 매니페스트 digest 갱신 + 클러스터에 공개키 배포
sed -i "s|digest: sha256:.*|digest: $DIGEST|" deploy/overlays/local/kustomization.yaml
kubectl -n kyverno create secret generic cosign-public-key \
  --from-file=cosign.pub=.out/cosign.pub --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "overlay digest 갱신, Kyverno 공개키 Secret 반영"
