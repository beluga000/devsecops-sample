#!/usr/bin/env bash
# 배포: 정책 먼저 적용 → 매니페스트 적용 → 롤아웃 대기
# 운영에서는 Argo CD/Flux 가 deploy/overlays/staging 을 pull 해서 같은 일을 한다.
source "$(dirname "$0")/../lib.sh"
cd "$ROOT_DIR"

log "Kyverno 정책 적용 (공통 + 로컬 서명 검증)"
# 서명 검증 정책에 공개키를 넣어 렌더링한다 (placeholder 줄을 같은 들여쓰기로 치환)
awk -v keyfile=.out/cosign.pub '
  /^ *__COSIGN_PUBLIC_KEY__ *$/ { match($0, /^ */); ind = substr($0, 1, RLENGTH)
                            while ((getline l < keyfile) > 0) print ind l; next }
  { print }' policy/kyverno/local/verify-images.yaml > .out/verify-images-local.yaml
kubectl apply -f policy/kyverno/common/ -f .out/verify-images-local.yaml
# ValidatingPolicy / ImageValidatingPolicy 는 상태를 .status.conditionStatus 아래에 둔다
kubectl wait --for=jsonpath='{.status.conditionStatus.ready}'=true vpol --all --timeout=120s
kubectl wait --for=jsonpath='{.status.conditionStatus.ready}'=true ivpol/verify-images-local --timeout=120s

log "매니페스트 적용 (deploy/overlays/local)"
kubectl apply -k deploy/overlays/local
kubectl -n devsecops-sample rollout status deploy/devsecops-sample --timeout=180s
kubectl -n devsecops-sample get pods -o wide
ok "배포 완료"
