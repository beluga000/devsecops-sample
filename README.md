# devsecops-sample

Zero-Trust 기반 DevSecOps 표준 파이프라인을 실제로 돌려 보기 위한 샘플 프로젝트입니다.
Go HTTP 서비스 하나를 **소스 → 빌드 → 서명/증명 → 배포 → 런타임**까지 통과시키며, 각 단계의 보안 게이트가 실제로 막는지 검증합니다.

- CI: GitHub Actions (OIDC keyless 서명, SLSA v1 provenance, GitOps PR)
- 로컬 재현: kind 클러스터 + TLS 로컬 레지스트리 + Kyverno (키 기반 서명)
- 원칙: 로컬과 CI가 **같은 스크립트, 같은 도구 버전(digest 고정)**을 쓴다

## 빠른 시작 (로컬)

필요: Docker, kubectl, Git Bash(Windows) 또는 bash, Go(선택)

```bash
bash scripts/local/demo.sh      # 전체 시연 (G1 → 클러스터 → 빌드/서명 → 배포 → 검증)
bash scripts/local/99-down.sh   # 정리
```

단계별 실행:

| 스크립트 | 하는 일 |
|---|---|
| `scripts/ci/scan-source.sh` | **G1 소스 게이트**: gitleaks, go test, golangci-lint(gosec), trivy fs(SCA/Secret/IaC), kyverno 정책 테스트, actionlint + zizmor |
| `scripts/local/10-kind-up.sh` | kind 클러스터(control-plane + worker), TLS 로컬 레지스트리, Kyverno 설치 |
| `scripts/local/20-build-sign.sh` | 빌드 → 푸시 → **G2 이미지 게이트**(syft SBOM, trivy) → cosign 서명 + SBOM/취약점 증명 → overlay digest 갱신 |
| `scripts/local/30-deploy.sh` | Kyverno 정책 적용 후 `deploy/overlays/local` 배포 |
| `scripts/local/40-verify.sh` | 보안 통제 검증 10건 + 실행 중인 프로세스의 커널 보안 속성 확인 |
| `scripts/local/50-argocd.sh` | **GitOps pull 배포**: Argo CD 설치(버전 + 매니페스트 SHA-256 고정) → main 의 `deploy/overlays/staging` 동기화. 이미지는 GitHub Actions 산출물, 검증은 운영용 정책(`policy/kyverno/github`) |

## 디렉터리 구조

```
cmd/server, internal/api     Go 서비스 (보안 헤더, 입력 allow-list, 서버 타임아웃, graceful shutdown)
Dockerfile                   멀티 스테이지, distroless static:nonroot, 베이스 이미지 digest 고정
deploy/base                  Namespace(PSA restricted), SA(토큰 미마운트), Deployment(하드닝), NetworkPolicy(default-deny)
deploy/overlays/local        kind 용 (digest 는 스크립트가 갱신, AppArmor 제거 패치)
deploy/overlays/staging      GitOps 대상 (digest 는 CI 가 PR 로 갱신, deploy/ 만 바뀐 main push 는 재빌드 안 함)
deploy/argocd                Argo CD AppProject(소스/대상/리소스 종류 제한) + kind 용 Application
policy/kyverno/common        워크로드 기본 정책 (ValidatingPolicy 6개, CEL) — PR 단계와 Admission 에서 같은 파일 사용
policy/kyverno/local         서명/증명 검증 (ImageValidatingPolicy, 키 기반)
policy/kyverno/github        서명/증명 검증 (ImageValidatingPolicy, GitHub OIDC keyless + SLSA v1)
policy/kyverno/tests         정책 단위 테스트 (정상/위반 리소스)
scripts/lib.sh               도구 이미지 버전 + digest 고정, 공통 함수
.github/workflows/ci.yml     표준 파이프라인 (게이트, GitOps PR)
.github/workflows/build.yml  빌드 + G2 + 서명/증명 재사용 워크플로 (SLSA Build L3 격리 빌더)
.github/workflows/scorecard.yml  OpenSSF Scorecard
```

## 설계와 구현 매핑

| 설계 단계 | 통제 | 구현 위치 |
|---|---|---|
| ① 커밋 (G0) | 비밀 유출 차단, 서명 커밋, 코드 소유자 리뷰 | `.pre-commit-config.yaml`, `.github/CODEOWNERS`, 브랜치 보호(아래) |
| ② CI (G1) | Secret / SAST / SCA / IaC / 정책 / 워크플로 보안 | `scripts/ci/scan-source.sh`, CodeQL, dependency-review |
| ② CI Runner | 최소 권한, Action SHA 고정, egress 감시, 자격 증명 비보존 | `ci.yml` (`permissions: {}`, harden-runner, `persist-credentials: false`) |
| ③ 산출물 (G2) | SBOM, 취약점 게이트, 서명, 증명, SLSA Build L3 provenance | `build.yml`(재사용 워크플로), `scripts/ci/scan-image.sh`, cosign keyless, `actions/attest-build-provenance` |
| ④ CD | GitOps(CI 는 클러스터 권한 없음), Admission 재검증 | `update-manifest` job, `policy/kyverno/*` |
| ④ 워크로드 | PSA restricted, non-root, seccomp, cap drop ALL, RO rootfs, AppArmor | `deploy/base/*`, `policy/kyverno/common` |
| ⑤ 런타임 | default-deny 네트워크, 라벨 기반 허용 | `deploy/base/networkpolicy.yaml` |
| 공급망 위생 | 의존성/베이스 이미지/Action 자동 갱신 (2주 cooldown) | `.github/dependabot.yml` |

### 게이트 기준

| 게이트 | 차단 조건 |
|---|---|
| G1 | 비밀 검출, 테스트 실패, lint/gosec 이슈, HIGH 이상 수정 가능 취약점, IaC HIGH 이상, 정책 위반, 워크플로 보안 이슈 |
| G2 | 수정 가능한 CRITICAL (HIGH 는 보고만, 결과는 증명으로 첨부) |
| Admission | 서명 없음, SBOM/취약점 증명 없음, 증명 내 CRITICAL 존재, 태그 참조, 비허용 레지스트리, 하드닝 누락 |

예외는 `.trivyignore.yaml` 에 ID, 사유, 만료일과 함께 등록합니다(만료되면 다시 차단).

## 로컬 검증 결과 (2026-12-01)

```
1) 네트워크
  PASS 허가 라벨 클라이언트 → allow
  PASS 라벨 없는 클라이언트 → deny (Connection timed out)
2) 공급망
  PASS 서명 + SBOM + 취약점 증명 있는 이미지 → allow
  PASS 서명 안 된 이미지 (CI 우회 빌드)      → deny
  PASS 태그 참조                              → deny
  PASS 허용되지 않은 레지스트리               → deny
3) 워크로드 하드닝
  PASS privileged / root / NET_ADMIN / 쓰기 가능 rootfs → 모두 deny
4) 런타임 (노드의 /proc/<pid>/status)
  Uid 65532 | CapEff 0000000000000000 | CapBnd 0000000000000000 | NoNewPrivs 1 | Seccomp 2
```

## 만들면서 확인된 사항

샘플을 실제로 돌리며 파이프라인이 잡아낸 문제와 호환성 이슈입니다. 표준을 정할 때 참고하세요.

1. **Go 1.25 계열 지원 종료로 인한 HIGH 취약점 4건**: G2 게이트가 표준 라이브러리 취약점(crypto/x509, net/http 등)을 잡았고, 수정 버전은 1.26 이상에만 있어 빌드 이미지를 Go 1.27.4 로 올렸습니다. 베이스 이미지의 지원 기간도 관리 대상입니다.
2. **cosign v3 ↔ Kyverno**: cosign v3 는 서명을 새 번들 형식(OCI 1.1 referrers)으로 저장하고, 기존 형식은 deprecated 입니다. Kyverno `ClusterPolicy` 의 `verifyImages` 는 이 형식을 찾지 못하므로 **`ImageValidatingPolicy`(policies.kyverno.io/v1)** 를 써야 합니다.
3. **`extractPayload` 반환값**: in-toto statement 전체를 돌려주므로 CEL 에서 `p.predicate....` 로 접근해야 합니다.
4. **로컬 레지스트리는 TLS 필요**: Kyverno 가 referrer 를 HTTPS 로만 조회합니다. 자체 서명 CA 를 Kyverno(`SSL_CERT_DIR`)와 containerd(`hosts.toml`)에 신뢰시키는 방식으로 insecure 옵션 없이 구성했습니다.
5. **Docker Desktop(WSL2) 커널은 AppArmor 미지원**: `appArmorProfile: RuntimeDefault` Pod 를 kubelet 이 거부하므로 로컬 overlay 에서만 제거합니다. 운영 노드에서는 유지합니다.
6. **trivy 는 작업 폴더의 `trivy.yaml` 을 자동으로 읽음**: 소스 검사 설정이 이미지 검사에 섞이지 않도록 `trivy-source.yaml` 로 분리했습니다.
7. **slsa-github-generator v2.1.0 의 provenance 를 Kyverno 가 읽지 못함**: 첫 CI 산출물을 운영용 정책으로 검증해 보니 서명, SBOM, 취약점 증명은 통과했지만 provenance 에서 거부됐습니다. 생성기가 기존 `.att` 태그 형식으로 저장하기 때문입니다. GitHub 공식 `actions/attest-build-provenance`(Sigstore bundle, OCI referrer)로 교체했습니다. 이후 빌드를 재사용 워크플로(`build.yml`)로 분리해 SLSA Build L3 로 올렸습니다(아래 8번).

8. **SLSA Build L3 = 재사용 워크플로 분리**: 빌드, 서명, provenance 생성을 `build.yml`(`workflow_call`, 입력 없음)로 옮기면 Fulcio 인증서의 서명 주체와 provenance 의 `runDetails.builder.id` 가 `build.yml` 이 되고, `buildDefinition.externalParameters.workflow` 에는 호출자 `ci.yml` 이 남습니다. 호출하는 워크플로가 빌드 step 이나 서명 신원을 바꿀 수 없으므로 "격리된 빌더가 서명한 위조 불가 provenance" 조건을 충족합니다. Kyverno 정책은 서명 주체(`build.yml`)와 호출자(`ci.yml`, main)를 함께 검사합니다. 정책을 바꾸면 이전 빌더(`ci.yml`)가 서명한 이미지는 거부되므로, 운영에서는 새 빌더로 만든 이미지를 먼저 배포한 뒤 정책을 바꾸는 순서를 지킵니다.
9. **서명 커밋 필수화와 봇 커밋**: ruleset 의 `required_signatures` 를 켜면 서명 없는 커밋은 push 할 수 없습니다. 러너에서 `git push` 하던 배포 봇 커밋은 REST API(`git/refs` + `PUT contents`)로 바꿨습니다. **GitHub App 설치 토큰**으로 author 를 지정하지 않고 만든 API 커밋은 GitHub 가 서명합니다(사용자 토큰으로 같은 API 를 호출하면 `unsigned`). 러너에 서명 키를 둘 필요가 없습니다.
10. **ClusterPolicy → ValidatingPolicy 이전**: 통제 하나를 정책 하나로 나눴습니다(`baseline-*` 6개). CLI 테스트와 Admission 거부 메시지에 어떤 통제가 걸렸는지 바로 나옵니다. `autogen.podControllers` 로 Deployment 등에도 같은 규칙이 생성되며, PR 단계 `kyverno apply` 와 클러스터 Admission 양쪽에서 동작을 확인했습니다. 이전 정책은 initContainer 의 하드닝, 리소스, 레지스트리를 검사하지 않았는데 이번에 범위를 넓혔습니다. 같은 파일을 여러 문서로 나눌 때 YAML anchor 는 `---` 경계를 넘지 못하므로 공통 부분은 반복해서 씁니다. 클러스터에서는 PSA restricted 가 Kyverno 보다 먼저 거부하므로, 정책 자체 검증은 PSA 를 `privileged` 로 둔 임시 네임스페이스에서 했습니다(이중 방어가 실제로 겹쳐 동작함).
11. **harden-runner audit → block**: 허용 목록은 audit 모드 실행 로그(Post harden-runner 단계의 `endpoint called ..., domain: ...` 줄)를 최근 14회 모아 만들었습니다. 같은 로그의 대문자 `DOMAIN ...` 목록은 harden-runner 가 내장한 악성 도메인 차단 목록이지 실제 접속이 아닙니다. 결과 업로드용 `productionresultssaN.blob.core.windows.net`, `run-actions-N-*.actions.githubusercontent.com` 처럼 실행마다 바뀌는 호스트는 와일드카드로 허용했습니다. `setup-go` 는 러너 tool cache 에 Go 가 있어 내려받지 않았지만, 러너 이미지가 바뀌면 GitHub release asset 에서 받으므로 그 호스트도 허용합니다.

12. **Argo CD GitOps pull 배포**: CI 는 클러스터 자격증명 없이 Git 에 배포 PR 만 올리고, 클러스터 안의 Argo CD 가 main 을 읽어 반영합니다. kind 에서 확인한 것:
    - 동기화: main 의 staging overlay 로 GHCR 이미지 Pod 2개가 Kyverno Admission(keyless 서명, SLSA provenance)을 통과해 기동
    - `selfHeal`: `kubectl scale --replicas=5` 를 약 1분 안에 Git 의 2 로 되돌림 (손으로 바꾼 상태는 남지 않음)
    - AppProject 범위 제한: 같은 프로젝트로 `kube-system` 을 대상으로 한 Application 은 `InvalidSpecError` 로 거부
    - Docker Desktop 의 AppArmor 미지원은 staging overlay 를 고치지 않고 kind 용 Application 의 `kustomize.patches` 로만 처리했습니다. Git 에 있는 운영 매니페스트와 로컬 차이가 Application 한 곳에 드러납니다.
    - Argo CD 를 우회해 `kubectl` 로 직접 바꿔도 Admission 정책은 그대로 적용되고, 바꾼 내용은 `selfHeal` 이 되돌립니다. 배포 경로를 Git 하나로 모으는 것이 GitOps 의 보안상 이점입니다.

## GitHub 에 올릴 때 설정할 것

1. 저장소 생성 후 push (`ghcr.io/<owner>/devsecops-sample` 로 이미지가 올라갑니다. owner 가 다르면 `policy/`, `CODEOWNERS`, `deploy/overlays/staging` 의 `beluga000` 을 바꿉니다)
2. **Ruleset `main-protection`** (main 브랜치): PR 필수, 승인 1명, Code Owners 리뷰, 새 커밋 시 기존 승인 무효화, 대화 해결 필수, 상태 검사 필수(`source-gate`, `codeql`, `dependency-review`), 삭제/force push 금지. 저장소 관리자는 **PR 을 통해서만** 우회 가능(1인 저장소에서 본인 PR 병합용)
3. **Ruleset `signed-commits`** (모든 브랜치 `~ALL`, 우회 없음): `required_signatures`. 서명 없는 커밋은 어느 브랜치에도 push 할 수 없습니다(GH013). main 만 대상으로 하면 squash 병합 커밋은 원래 GitHub 가 서명하므로 효과가 거의 없어 전체 브랜치에 겁니다. Dependabot 커밋과 App 토큰 API 커밋은 GitHub 가 서명하므로 통과합니다
4. **Environment `staging`**: 배포 브랜치를 `main` 으로 제한
5. **배포 전용 GitHub App** (GitOps PR 생성용, `GITHUB_TOKEN` 으로 만든 PR 은 CI 가 돌지 않기 때문)
   - Settings → Developer settings → GitHub Apps → New GitHub App
   - Webhook 비활성화, Repository permissions: **Contents: Read and write**, **Pull requests: Read and write** (나머지 없음)
   - "Only on this account" 로 만든 뒤 이 저장소에만 설치
   - 저장소 Settings → Secrets and variables → Actions: Variable `DEPLOY_APP_CLIENT_ID`, Secret `DEPLOY_APP_PRIVATE_KEY`(App 에서 생성한 .pem 전체)
6. **개발자 커밋 서명 (SSH)**
   ```bash
   gh auth refresh -h github.com -s admin:ssh_signing_key
   ssh-keygen -t ed25519 -C "git-signing" -f ~/.ssh/id_ed25519_signing
   gh ssh-key add ~/.ssh/id_ed25519_signing.pub --type signing --title "git-signing"
   git config gpg.format ssh
   git config user.signingkey ~/.ssh/id_ed25519_signing.pub
   git config commit.gpgsign true        # 저장소 단위. 모든 저장소에 적용하려면 --global
   ```
   `user.email` 은 GitHub 계정에 등록된(또는 noreply) 주소여야 Verified 로 표시됩니다.
7. **Settings → Code security**: Secret scanning + Push protection, Dependabot alerts 활성화
8. 운영 클러스터: Kyverno 설치 후 `policy/kyverno/common` + `policy/kyverno/github` 적용, Argo CD 에 `deploy/argocd/project.yaml` 과 Application(kind 용 예시: `application-kind.yaml`, 운영에서는 AppArmor 패치 제외)을 적용해 `deploy/overlays/staging` 을 동기화

## 남은 과제

- [x] GitHub 에서 실제 실행: keyless 서명, SBOM/취약점 증명을 Sigstore 공개 인프라와 Kyverno(운영용 정책)로 검증 완료
- [x] 빌드를 재사용 워크플로(`build.yml`)로 분리해 SLSA Build L3 충족
- [x] 서명된 커밋 필수화 (ruleset `signed-commits`: 모든 브랜치, 우회 없음. 개발자 SSH 서명 + 봇 API 커밋)
- [x] `policy/kyverno/common` 을 `ValidatingPolicy`(CEL) 로 이전 (통제별 6개, initContainers 까지 검사 범위 확대)
- [x] harden-runner `egress-policy: audit` → 수집된 목록으로 `block` 전환 (source-gate, build. codeql/dependency-review/update-manifest 는 미적용)
- [x] Argo CD 를 kind 에 올려 GitOps pull 배포까지 로컬 재현 (AppProject 최소 권한, 자동 동기화 + selfHeal)
- [ ] 런타임 탐지(Falco/Tetragon), 서비스 간 mTLS(SPIFFE/SPIRE 또는 서비스 메시)
- [ ] DAST(OWASP ZAP) 를 staging 배포 후 단계로 추가
