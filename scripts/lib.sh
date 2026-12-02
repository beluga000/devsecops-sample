#!/usr/bin/env bash
# 공통 함수와 고정(pin)된 도구 이미지. CI 와 로컬이 같은 버전을 쓴다.
set -euo pipefail

# 보안 도구는 태그 + digest 로 고정한다. 갱신은 PR 로만 한다.
TRIVY_IMG="aquasec/trivy:0.76.2@sha256:8f6bb947dbc528902e11f2f5be52f7b519f6a39d5d148f41166f2040499768fb"
SYFT_IMG="anchore/syft:v1.57.1@sha256:03215d0e98b661d0ecbc8575dbc14d65be1743b5de5df6410aecb7e80f95b060"
GITLEAKS_IMG="ghcr.io/gitleaks/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f"
COSIGN_IMG="ghcr.io/sigstore/cosign/cosign:v3.1.4@sha256:0f06154836d2de34f887a5c273506d52ca43edaa1d9e53e6510fa78a48f69c2d"
KYVERNO_CLI_IMG="ghcr.io/kyverno/kyverno-cli:v1.19.2@sha256:322ec5044d600930cb3af0e56dc33154a2d1d1fba58f4cadad3f47be7e78b11c"
GOLANGCI_IMG="golangci/golangci-lint:v2.15.0@sha256:fbfcfd12a6f8d7f1b97b3362ca80fc2a244d46863148c73cb88e7793af96c481"
ACTIONLINT_IMG="rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667"
ZIZMOR_IMG="ghcr.io/zizmorcore/zizmor:1.32.0@sha256:3014cc8f68f663935f69b3c3e0e41f5ce102b268d97db13db0f62208747f860d"
REGISTRY_IMG="registry:2@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373"
CURL_IMG="curlimages/curl:8.17.0@sha256:935d9100e9ba842cdb060de42472c7ca90cfe9a7c96e4dacb55e79e560b3ff40"

KIND_VERSION="v0.33.0"
KYVERNO_VERSION="v1.19.2"
# Argo CD 설치 매니페스트는 버전과 SHA-256 을 함께 고정한다 (내용이 바뀌면 설치 중단)
ARGOCD_VERSION="v3.6.3"
ARGOCD_INSTALL_SHA256="22b404352546b3bd000cd8354de793e8ca748fc8f3b2798cefe397dc4cafef27"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$ROOT_DIR/.out"
TOOLS_DIR="$ROOT_DIR/.tools"
mkdir -p "$OUT_DIR" "$TOOLS_DIR"

# Git Bash(Windows)에서 docker -v 경로가 바뀌지 않도록 한다.
export MSYS_NO_PATHCONV=1

# docker 에 넘길 호스트 경로 (Windows 는 C:/... 형태)
host_path() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
HOST_ROOT="$(host_path "$ROOT_DIR")"

# 도구 컨테이너 실행: 소스는 읽기 전용, 결과는 .out 에만 쓴다.
# 첫 인자가 --net=<name> 이면 해당 docker 네트워크에 붙인다 (로컬 레지스트리 접근용).
run_tool() {
  local net=()
  if [[ "${1:-}" == --net=* ]]; then net=(--network "${1#--net=}"); shift; fi
  docker run --rm "${net[@]}" \
    -v "$HOST_ROOT:/src:ro" \
    -v "$HOST_ROOT/.out:/out" \
    -v devsecops-tool-cache:/cache \
    -e TRIVY_CACHE_DIR=/cache/trivy \
    -e GOLANGCI_LINT_CACHE=/cache/golangci \
    -e GOCACHE=/cache/go-build -e GOMODCACHE=/cache/gomod \
    -w /src "$@"
}

log()  { printf '\n\033[1;36m▶ %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m✔ %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31m✘ %s\033[0m\n' "$*" >&2; exit 1; }
