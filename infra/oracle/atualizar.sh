#!/usr/bin/env bash
# Reconstrói as imagens com a versão mais nova das calculadoras (tabelas oficiais atualizadas).
# Agende no cron da VPS:  0 4 * * 1  bash ~/simulador-rtc-simples/infra/oracle/atualizar.sh >> ~/atualizar.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/.."
git -C .. pull --ff-only || true
docker compose build --pull --no-cache regime-regular simples
docker compose up -d
docker image prune -f
