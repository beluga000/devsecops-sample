#!/usr/bin/env bash
# 전체 시연: G1 소스 게이트 → 클러스터 준비 → 빌드/G2/서명 → 배포 → 통제 검증
set -euo pipefail
cd "$(dirname "$0")/../.."
bash scripts/ci/scan-source.sh
bash scripts/local/10-kind-up.sh
bash scripts/local/20-build-sign.sh
bash scripts/local/30-deploy.sh
bash scripts/local/40-verify.sh
