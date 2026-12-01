#!/usr/bin/env bash
# 로컬 시연 환경: kind 클러스터 + 로컬 레지스트리 + Kyverno
#   레지스트리: 호스트에서는 localhost:5001, 클러스터/도구 컨테이너에서는 kind-registry:5000
source "$(dirname "$0")/../lib.sh"

CLUSTER=devsecops
REG_NAME=kind-registry

# 1) kind 바이너리 (버전 고정 + SHA256 검증)
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) KIND_ASSET=kind-windows-amd64; KIND="$TOOLS_DIR/kind.exe" ;;
  Darwin) KIND_ASSET=kind-darwin-$(uname -m | sed 's/x86_64/amd64/'); KIND="$TOOLS_DIR/kind" ;;
  *) KIND_ASSET=kind-linux-amd64; KIND="$TOOLS_DIR/kind" ;;
esac
if [[ ! -x "$KIND" ]]; then
  log "kind $KIND_VERSION 다운로드 및 체크섬 검증"
  base="https://github.com/kubernetes-sigs/kind/releases/download/$KIND_VERSION"
  dl="$TOOLS_DIR/dl" && mkdir -p "$dl"
  curl -fsSL "$base/$KIND_ASSET" > "$dl/$KIND_ASSET"  # -o 는 Windows 한글 경로에서 실패
  curl -fsSL "$base/$KIND_ASSET.sha256sum" > "$dl/$KIND_ASSET.sha256sum"
  (cd "$dl" && sha256sum -c "$KIND_ASSET.sha256sum") || fail "kind 체크섬 불일치"
  mv "$dl/$KIND_ASSET" "$KIND" && chmod +x "$KIND" && rm -rf "$dl"
fi
ok "kind: $("$KIND" version)"

# 2) 클러스터
if ! "$KIND" get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  log "kind 클러스터 생성 ($CLUSTER)"
  "$KIND" create cluster --name "$CLUSTER" --wait 120s --config - <<'EOF'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
containerdConfigPatches:
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry]
      config_path = "/etc/containerd/certs.d"
nodes:
  - role: control-plane
  - role: worker
EOF
fi
kubectl config use-context "kind-$CLUSTER" >/dev/null
ok "클러스터 준비 완료"

# 3) 로컬 레지스트리 (TLS, kind 네트워크에 연결)
#    Kyverno ImageValidatingPolicy 는 cosign v3 서명(OCI referrers)을 HTTPS 로만 조회하므로 TLS 가 필요하다.
cd "$ROOT_DIR"
CERT_DIR=".out/registry-certs"  # Windows 네이티브 openssl 을 위해 상대 경로 사용
if [[ ! -f "$CERT_DIR/tls.crt" ]]; then
  log "로컬 레지스트리용 자체 서명 인증서 생성"
  mkdir -p "$CERT_DIR"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
    -subj "/CN=$REG_NAME" \
    -addext "subjectAltName=DNS:$REG_NAME,DNS:localhost,IP:127.0.0.1" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -keyout "$CERT_DIR/tls.key" -out "$CERT_DIR/tls.crt" 2>/dev/null
fi
if ! docker inspect "$REG_NAME" >/dev/null 2>&1; then
  log "로컬 레지스트리 실행 (https://localhost:5001)"
  docker run -d --restart=always --name "$REG_NAME" -p 127.0.0.1:5001:5000 --network kind \
    -v "$(host_path "$CERT_DIR"):/certs:ro" \
    -e REGISTRY_HTTP_TLS_CERTIFICATE=/certs/tls.crt -e REGISTRY_HTTP_TLS_KEY=/certs/tls.key \
    "$REGISTRY_IMG" >/dev/null
fi
# 각 노드의 containerd 가 kind-registry:5000 인증서를 신뢰하도록 CA 와 hosts.toml 배포
for node in $("$KIND" get nodes --name "$CLUSTER"); do
  d="/etc/containerd/certs.d/$REG_NAME:5000"
  docker exec "$node" mkdir -p "$d"
  docker exec -i "$node" cp /dev/stdin "$d/ca.crt" < "$CERT_DIR/tls.crt"
  docker exec -i "$node" cp /dev/stdin "$d/hosts.toml" <<EOF
server = "https://$REG_NAME:5000"
[host."https://$REG_NAME:5000"]
  ca = "$d/ca.crt"
EOF
done
ok "레지스트리: localhost:5001 (클러스터 내부 $REG_NAME:5000)"

# 4) Kyverno
if ! kubectl get ns kyverno >/dev/null 2>&1; then
  log "Kyverno $KYVERNO_VERSION 설치"
  kubectl create -f "https://github.com/kyverno/kyverno/releases/download/$KYVERNO_VERSION/install.yaml" >/dev/null
fi
# 로컬 레지스트리 CA 를 Kyverno 가 신뢰하도록 마운트 (insecure 옵션 없이 TLS 검증 유지)
kubectl -n kyverno create configmap registry-ca --from-file=kind-registry.crt="$CERT_DIR/tls.crt" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
if ! kubectl -n kyverno get deploy kyverno-admission-controller -o jsonpath='{.spec.template.spec.volumes[*].name}' | grep -qw registry-ca; then
  kubectl -n kyverno patch deploy kyverno-admission-controller --type json -p '[
    {"op":"add","path":"/spec/template/spec/volumes/-","value":{"name":"registry-ca","configMap":{"name":"registry-ca"}}},
    {"op":"add","path":"/spec/template/spec/containers/0/volumeMounts/-","value":{"name":"registry-ca","mountPath":"/etc/registry-ca","readOnly":true}},
    {"op":"add","path":"/spec/template/spec/containers/0/env/-","value":{"name":"SSL_CERT_DIR","value":"/etc/registry-ca"}}
  ]' >/dev/null
fi
kubectl -n kyverno rollout status deploy --timeout=300s
ok "Kyverno 준비 완료"
