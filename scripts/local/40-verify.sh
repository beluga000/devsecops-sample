#!/usr/bin/env bash
# 보안 통제 검증: "허용돼야 할 것은 허용, 막혀야 할 것은 차단"을 실제로 확인한다.
source "$(dirname "$0")/../lib.sh"
cd "$ROOT_DIR"

NS=devsecops-sample
SVC="http://devsecops-sample.$NS.svc/api/v1/hello?name=zero-trust"
PASS=0; FAILS=0
expect() { # expect <설명> <기대: allow|deny> <명령...>
  local desc=$1 want=$2; shift 2
  local out rc=0
  out=$("$@" 2>&1) || rc=$?
  local got=allow; [[ $rc -ne 0 ]] && got=deny
  if [[ $got == "$want" ]]; then
    PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %-48s → %s\n' "$desc" "$got"
  else
    FAILS=$((FAILS+1)); printf '  \033[31mFAIL\033[0m %-48s → %s (기대: %s)\n' "$desc" "$got" "$want"
  fi
  # 차단 사유 한 줄 요약
  [[ $got == deny ]] && grep -oE '(denied the request: .{0,140}|violates PodSecurity.{0,120}|timed out.{0,40}|Connection timed out|Failed to connect.{0,40})' <<<"$(tr '\n' ' ' <<<"$out" | tr -s ' ')" | head -1 | sed 's/^/         └ /'
  return 0
}

# 하드닝은 다 갖추고 이미지만 바꿔 끼운 Pod (서명/레지스트리 정책만 시험하기 위함)
pod_with_image() {
  cat <<EOF
apiVersion: v1
kind: Pod
metadata: { name: probe, namespace: $NS }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 65532, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: c
      image: $1
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities: { drop: ["ALL"] }
      resources: { requests: { cpu: 10m, memory: 16Mi }, limits: { memory: 32Mi } }
EOF
}
dry_run() { kubectl apply --dry-run=server -f - ; }

curl_from() { # curl_from <라벨>
  kubectl run "curl-$RANDOM" -n default --rm -i --restart=Never --quiet \
    --labels="$1" --image="$CURL_IMG" --command -- curl -sS -m 5 -f "$SVC"
}

log "1) 네트워크: default-deny + 허가된 클라이언트만 허용 (NetworkPolicy)"
expect "허가 라벨(devsecops.io/client=authorized) 클라이언트" allow curl_from "devsecops.io/client=authorized"
expect "라벨 없는 클라이언트" deny curl_from "app=random"

log "2) 공급망: 서명/증명 검증 (Kyverno ImageValidatingPolicy)"
SIGNED="$(cat .out/image.txt)"
expect "서명 + SBOM + 취약점 증명 있는 이미지" allow dry_run < <(pod_with_image "$SIGNED")
# 같은 소스, 다른 빌드 → 서명 안 된 digest
docker build -q --build-arg VERSION=unsigned -t localhost:5001/devsecops-sample:unsigned . >/dev/null
docker push -q localhost:5001/devsecops-sample:unsigned >/dev/null
UNSIGNED="kind-registry:5000/devsecops-sample@$(docker inspect --format '{{index .RepoDigests 0}}' localhost:5001/devsecops-sample:unsigned | cut -d@ -f2)"
expect "서명 안 된 이미지 (CI 우회 빌드)" deny dry_run < <(pod_with_image "$UNSIGNED")
expect "태그 참조 (digest 아님)" deny dry_run < <(pod_with_image "kind-registry:5000/devsecops-sample:unsigned")
expect "허용되지 않은 레지스트리 (docker.io)" deny dry_run < <(pod_with_image "$CURL_IMG")

log "3) 워크로드 하드닝 (Pod Security Admission restricted + Kyverno)"
expect "privileged 컨테이너" deny dry_run < <(pod_with_image "$SIGNED" | sed 's/allowPrivilegeEscalation: false/privileged: true/')
expect "root 실행 (runAsNonRoot=false)" deny dry_run < <(pod_with_image "$SIGNED" | sed 's/runAsNonRoot: true, runAsUser: 65532/runAsNonRoot: false, runAsUser: 0/')
expect "capability 추가 (NET_ADMIN)" deny dry_run < <(pod_with_image "$SIGNED" | sed 's/drop: \["ALL"\]/drop: ["ALL"], add: ["NET_ADMIN"]/')
expect "쓰기 가능한 루트 파일시스템" deny dry_run < <(pod_with_image "$SIGNED" | sed 's/readOnlyRootFilesystem: true/readOnlyRootFilesystem: false/')

log "4) 런타임: 실제 프로세스의 커널 보안 속성 (노드에서 /proc 확인)"
for node in $(kubectl get pods -n "$NS" -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\n' | sort -u); do
  docker exec "$node" sh -c 'for p in $(pgrep -x server); do echo "  [$p] $(grep -E "^(Uid|NoNewPrivs|Seccomp|CapEff|CapBnd)" /proc/$p/status | tr -s "\t" " " | paste -sd"|" -)"; done'
done
echo "  기대값: Uid 65532(non-root), NoNewPrivs 1, Seccomp 2(filter), CapEff/CapBnd 0000000000000000"

echo
if [[ $FAILS -eq 0 ]]; then ok "검증 $PASS건 모두 통과"; else fail "검증 실패 $FAILS건 / 통과 $PASS건"; fi
