#!/usr/bin/env bash
# GitOps pull 배포 재현: kind 에 Argo CD 를 올리고 main 의 deploy/overlays/staging 을 동기화한다.
#   - 이미지는 GitHub Actions 가 만든 ghcr.io 이미지 (keyless 서명 + SLSA provenance)
#   - Admission 은 운영용 정책(policy/kyverno/github)으로 검증한다
#   - 30-deploy.sh 의 로컬 배포가 있으면 같은 이름의 리소스를 Argo CD 가 넘겨받는다
source "$(dirname "$0")/../lib.sh"
cd "$ROOT_DIR"

log "Kyverno 정책 적용 (공통 + GitHub keyless 검증)"
kubectl apply -f policy/kyverno/common/ -f policy/kyverno/github/
kubectl wait --for=jsonpath='{.status.conditionStatus.ready}'=true vpol --all --timeout=120s
kubectl wait --for=jsonpath='{.status.conditionStatus.ready}'=true ivpol/verify-images-github --timeout=120s

log "Argo CD ${ARGOCD_VERSION} 설치 (매니페스트 SHA-256 확인)"
manifest="$OUT_DIR/argocd-install-${ARGOCD_VERSION}.yaml"
# Windows 용 curl/kubectl 은 MSYS 경로(/c/...)를 못 읽으므로 리다이렉트로 주고받는다
curl -fsSL "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml" > "$manifest"
echo "${ARGOCD_INSTALL_SHA256}  $manifest" | sha256sum -c - >/dev/null || fail "Argo CD 매니페스트 해시 불일치"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
# CRD 가 커서 client-side apply 의 last-applied 주석 한도를 넘으므로 server-side apply 를 쓴다
kubectl apply -n argocd --server-side --force-conflicts -f - < "$manifest" >/dev/null
kubectl -n argocd rollout status deploy --timeout=300s
kubectl -n argocd rollout status sts/argocd-application-controller --timeout=300s

log "AppProject + Application 적용"
kubectl apply -f deploy/argocd/project.yaml -f deploy/argocd/application-kind.yaml

log "동기화 대기 (Synced + Healthy)"
for _ in $(seq 1 60); do
  st=$(kubectl -n argocd get app devsecops-sample-staging \
        -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null || true)
  [[ "$st" == "Synced/Healthy" ]] && break
  sleep 5
done
[[ "$st" == "Synced/Healthy" ]] || fail "동기화 실패: $st"
kubectl -n argocd get app devsecops-sample-staging \
  -o jsonpath='revision={.status.sync.revision}{"\n"}'
kubectl -n devsecops-sample get pods \
  -o jsonpath='{range .items[*]}{.metadata.name} {.status.phase} {.spec.containers[0].image}{"\n"}{end}'
ok "GitOps 동기화 완료 (UI: kubectl -n argocd port-forward svc/argocd-server 8080:443)"
