#!/usr/bin/env bash
# Mantém o subdomínio gratuito do DuckDNS apontando para o IP público da VPS.
# Edite as duas variáveis e agende no cron:  */30 * * * *  bash ~/simulador-rtc-simples/infra/oracle/duckdns.sh
SUBDOMINIO="seu-subdominio"   # sem .duckdns.org
TOKEN="seu-token-do-duckdns"
curl -fsS "https://www.duckdns.org/update?domains=${SUBDOMINIO}&token=${TOKEN}&ip=" -o /dev/null
