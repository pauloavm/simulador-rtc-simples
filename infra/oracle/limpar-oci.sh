#!/usr/bin/env bash
# Encontra (e, com --executar, apaga) recursos SEM USO na Oracle Cloud, em todos os compartimentos.
# Feito para o OCI Cloud Shell (Console → ícone ">_" no topo), que já vem autenticado e com oci + jq.
#
# Uso:
#   bash limpar-oci.sh                # SIMULAÇÃO: só lista o que seria apagado (padrão, não muda nada)
#   bash limpar-oci.sh --executar     # apaga, pedindo confirmação [s/N] para cada categoria
# Opções:
#   --regiao <nome>      região a limpar (padrão: sa-saopaulo-1)
#   --tenancy <ocid>     OCID da tenancy (padrão: $OCI_TENANCY, que o Cloud Shell já define)
#
# O que conta como "sem uso":
#   1. Instâncias PARADAS (STOPPED)        → terminadas junto com o boot volume
#   2. Block volumes não anexados
#   3. Boot volumes não anexados (sobras de instâncias terminadas com "preservar boot volume")
#   4. Backups de block volume e de boot volume
#   5. IPs públicos reservados sem uso
#   6. VCNs sem nenhuma VNIC/IP privado nas sub-redes (apaga sub-redes, gateways, tabelas etc. e a VCN)
#
# Proteção: qualquer recurso com a tag livre (freeform tag) "manter" é ignorado.
# Não mexe em: IAM, compartimentos, políticas, Object Storage, bancos, load balancers, instâncias rodando.
set -uo pipefail

REGIAO="sa-saopaulo-1"
TENANCY="${OCI_TENANCY:-}"
EXECUTAR=0

while [ $# -gt 0 ]; do
  case "$1" in
    --executar) EXECUTAR=1 ;;
    --regiao) REGIAO="$2"; shift ;;
    --tenancy) TENANCY="$2"; shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; exit 2 ;;
  esac
  shift
done

command -v oci >/dev/null || { echo "oci CLI não encontrada. Rode no OCI Cloud Shell." >&2; exit 1; }
command -v jq  >/dev/null || { echo "jq não encontrado." >&2; exit 1; }

if [ -z "$TENANCY" ] && [ -f "$HOME/.oci/config" ]; then
  TENANCY=$(awk -F= '/^tenancy/{gsub(/ /,"",$2); print $2; exit}' "$HOME/.oci/config")
fi
[ -n "$TENANCY" ] || { echo "Não achei o OCID da tenancy. Passe --tenancy ocid1.tenancy..." >&2; exit 1; }

TMP_ERR=$(mktemp); trap 'rm -f "$TMP_ERR"' EXIT
TOTAL=0; APAGADOS=0; FALHAS=0
SEM_TAG_MANTER='select((."freeform-tags".manter // null) == null)'

o() { oci --region "$REGIAO" "$@"; }

# Roda uma consulta oci e devolve o JSON (vazio quando não há resultados). Retorna 1 se a chamada falhar.
consultar() {
  local out
  if ! out=$(o "$@" 2>"$TMP_ERR"); then
    echo "  ! consulta falhou: oci $* → $(head -c 300 "$TMP_ERR")" >&2
    return 1
  fi
  printf '%s' "$out"
}

# Executa um comando de exclusão com até 5 tentativas (dependências levam alguns segundos para sumir).
tentar() {
  local i
  for i in 1 2 3 4 5; do
    if o "$@" >/dev/null 2>"$TMP_ERR"; then return 0; fi
    [ "$i" -lt 5 ] && sleep 15
  done
  echo "  ! falhou: oci $* → $(head -c 300 "$TMP_ERR")" >&2
  return 1
}

confirmar() {
  local r
  read -r -p "  $1 [s/N] " r </dev/tty || return 1
  [[ "$r" =~ ^[sS]$ ]]
}

# ---------------------------------------------------------------- contexto
echo ">> Região: $REGIAO"
COMP_JSON=$(consultar iam compartment list --compartment-id "$TENANCY" --compartment-id-in-subtree true \
  --all --lifecycle-state ACTIVE) || exit 1
declare -A NOME_COMP=(["$TENANCY"]="raiz")
COMPARTIMENTOS=("$TENANCY")
while IFS=$'\t' read -r id nome; do
  [ -n "$id" ] && { COMPARTIMENTOS+=("$id"); NOME_COMP["$id"]="$nome"; }
done < <(jq -r '.data[]? | [.id, .name] | @tsv' <<<"$COMP_JSON")
mapfile -t ADS < <(consultar iam availability-domain list --compartment-id "$TENANCY" | jq -r '.data[]?.name')
echo ">> ${#COMPARTIMENTOS[@]} compartimento(s), ${#ADS[@]} availability domain(s)"
if [ "$EXECUTAR" = 1 ]; then
  echo ">> MODO EXECUÇÃO: os itens confirmados serão APAGADOS DE FORMA PERMANENTE."
else
  echo ">> MODO SIMULAÇÃO: nada será apagado. Use --executar para apagar."
fi

# ---------------------------------------------------------------- coletores
# Cada coletor preenche ITENS com linhas "ocid<TAB>descrição". Se uma consulta essencial falhar,
# a categoria inteira é descartada (melhor não apagar nada do que apagar algo em uso).

coletar_instancias() {
  ITENS=()
  local c out
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar compute instance list --compartment-id "$c" --all --lifecycle-state STOPPED) || continue
    while IFS=$'\t' read -r id nome shape; do
      [ -n "$id" ] && ITENS+=("$id"$'\t'"$nome ($shape) [${NOME_COMP[$c]}]")
    done < <(jq -r ".data[]? | $SEM_TAG_MANTER | [.id, .\"display-name\", .shape] | @tsv" <<<"$out")
  done
}
apagar_instancia() { tentar compute instance terminate --instance-id "$1" --preserve-boot-volume false --force; }

coletar_volumes() {
  ITENS=()
  local c out anexados=""
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar compute volume-attachment list --compartment-id "$c" --all) || { ITENS=(); return; }
    anexados+=$(jq -r '.data[]? | select(."lifecycle-state" != "DETACHED") | ."volume-id"' <<<"$out")$'\n'
  done
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar bv volume list --compartment-id "$c" --all --lifecycle-state AVAILABLE) || continue
    while IFS=$'\t' read -r id nome gb; do
      [ -n "$id" ] && ! grep -qxF "$id" <<<"$anexados" && ITENS+=("$id"$'\t'"$nome (${gb} GB) [${NOME_COMP[$c]}]")
    done < <(jq -r ".data[]? | $SEM_TAG_MANTER | [.id, .\"display-name\", .\"size-in-gbs\"] | @tsv" <<<"$out")
  done
}
apagar_volume() { tentar bv volume delete --volume-id "$1" --force; }

coletar_boot_volumes() {
  ITENS=()
  local c ad out anexados=""
  for c in "${COMPARTIMENTOS[@]}"; do
    for ad in "${ADS[@]}"; do
      out=$(consultar compute boot-volume-attachment list --compartment-id "$c" --availability-domain "$ad" --all) \
        || { ITENS=(); return; }
      anexados+=$(jq -r '.data[]? | select(."lifecycle-state" != "DETACHED") | ."boot-volume-id"' <<<"$out")$'\n'
    done
  done
  for c in "${COMPARTIMENTOS[@]}"; do
    for ad in "${ADS[@]}"; do
      out=$(consultar bv boot-volume list --compartment-id "$c" --availability-domain "$ad" --all) || continue
      while IFS=$'\t' read -r id nome gb; do
        [ -n "$id" ] && ! grep -qxF "$id" <<<"$anexados" && ITENS+=("$id"$'\t'"$nome (${gb} GB) [${NOME_COMP[$c]}]")
      done < <(jq -r ".data[]? | select(.\"lifecycle-state\" == \"AVAILABLE\") | $SEM_TAG_MANTER
                     | [.id, .\"display-name\", .\"size-in-gbs\"] | @tsv" <<<"$out")
    done
  done
}
apagar_boot_volume() { tentar bv boot-volume delete --boot-volume-id "$1" --force; }

coletar_backups() {
  ITENS=()
  local c out
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar bv backup list --compartment-id "$c" --all) || continue
    while IFS=$'\t' read -r id nome data; do
      [ -n "$id" ] && ITENS+=("$id"$'\t'"$nome (${data:0:10}) [${NOME_COMP[$c]}]")
    done < <(jq -r ".data[]? | select(.\"lifecycle-state\" == \"AVAILABLE\") | $SEM_TAG_MANTER
                   | [.id, .\"display-name\", .\"time-created\"] | @tsv" <<<"$out")
  done
}
apagar_backup() { tentar bv backup delete --volume-backup-id "$1" --force; }

coletar_boot_backups() {
  ITENS=()
  local c out
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar bv boot-volume-backup list --compartment-id "$c" --all) || continue
    while IFS=$'\t' read -r id nome data; do
      [ -n "$id" ] && ITENS+=("$id"$'\t'"$nome (${data:0:10}) [${NOME_COMP[$c]}]")
    done < <(jq -r ".data[]? | select(.\"lifecycle-state\" == \"AVAILABLE\") | $SEM_TAG_MANTER
                   | [.id, .\"display-name\", .\"time-created\"] | @tsv" <<<"$out")
  done
}
apagar_boot_backup() { tentar bv boot-volume-backup delete --boot-volume-backup-id "$1" --force; }

coletar_ips() {
  ITENS=()
  local c out
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar network public-ip list --scope REGION --lifetime RESERVED --compartment-id "$c" --all) || continue
    while IFS=$'\t' read -r id nome ip; do
      [ -n "$id" ] && ITENS+=("$id"$'\t'"$ip $nome [${NOME_COMP[$c]}]")
    done < <(jq -r ".data[]? | select(.\"lifecycle-state\" == \"AVAILABLE\" and .\"assigned-entity-id\" == null)
                   | $SEM_TAG_MANTER | [.id, .\"display-name\", .\"ip-address\"] | @tsv" <<<"$out")
  done
}
apagar_ip() { tentar network public-ip delete --public-ip-id "$1" --force; }

coletar_vcns() {
  ITENS=()
  local c out sub_rede subredes="" vcn nome cidr em_uso n
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar network subnet list --compartment-id "$c" --all) || { ITENS=(); return; }
    subredes+=$(jq -r '.data[]? | select(."lifecycle-state" != "TERMINATED") | [."vcn-id", .id] | @tsv' <<<"$out")$'\n'
  done
  for c in "${COMPARTIMENTOS[@]}"; do
    out=$(consultar network vcn list --compartment-id "$c" --all --lifecycle-state AVAILABLE) || continue
    while IFS=$'\t' read -r vcn nome cidr; do
      [ -n "$vcn" ] || continue
      em_uso=0
      for sub_rede in $(awk -F'\t' -v v="$vcn" '$1 == v {print $2}' <<<"$subredes"); do
        if ! out=$(consultar network private-ip list --subnet-id "$sub_rede" --all); then em_uso=1; break; fi
        n=$(jq -n '[inputs | .data[]?] | length' <<<"$out")
        if [ "$n" -gt 0 ]; then em_uso=1; break; fi
      done
      [ "$em_uso" = 0 ] && ITENS+=("$vcn"$'\t'"$nome ($cidr) [${NOME_COMP[$c]}]")
    done < <(jq -r ".data[]? | $SEM_TAG_MANTER | [.id, .\"display-name\", .\"cidr-block\"] | @tsv" <<<"$out")
  done
}

# Lista os OCIDs de um tipo de recurso de rede ligado à VCN, em todos os compartimentos.
ids_da_vcn() { # <recurso> <vcn>
  local c
  for c in "${COMPARTIMENTOS[@]}"; do
    consultar network "$1" list --compartment-id "$c" --vcn-id "$2" --all \
      | jq -r '.data[]? | select(."lifecycle-state" | IN("TERMINATED","TERMINATING","DETACHED","DETACHING") | not) | .id'
  done
}

apagar_vcn() {
  local vcn=$1 info drt dsl ddhcp id ok=0
  info=$(consultar network vcn get --vcn-id "$vcn") || return 1
  drt=$(jq -r '.data."default-route-table-id"' <<<"$info")
  dsl=$(jq -r '.data."default-security-list-id"' <<<"$info")
  ddhcp=$(jq -r '.data."default-dhcp-options-id"' <<<"$info")

  for id in $(ids_da_vcn subnet "$vcn"); do tentar network subnet delete --subnet-id "$id" --force; done
  # A tabela de rotas padrão não pode ser apagada, mas precisa largar as rotas para os gateways saírem.
  tentar network route-table update --rt-id "$drt" --route-rules '[]' --force
  for id in $(ids_da_vcn route-table "$vcn"); do
    [ "$id" != "$drt" ] && tentar network route-table delete --rt-id "$id" --force
  done
  for id in $(ids_da_vcn security-list "$vcn"); do
    [ "$id" != "$dsl" ] && tentar network security-list delete --security-list-id "$id" --force
  done
  for id in $(ids_da_vcn nsg "$vcn"); do tentar network nsg delete --nsg-id "$id" --force; done
  for id in $(ids_da_vcn internet-gateway "$vcn"); do tentar network internet-gateway delete --ig-id "$id" --force; done
  for id in $(ids_da_vcn nat-gateway "$vcn"); do tentar network nat-gateway delete --nat-gateway-id "$id" --force; done
  for id in $(ids_da_vcn service-gateway "$vcn"); do
    tentar network service-gateway delete --service-gateway-id "$id" --force
  done
  for id in $(ids_da_vcn local-peering-gateway "$vcn"); do
    tentar network local-peering-gateway delete --local-peering-gateway-id "$id" --force
  done
  for id in $(ids_da_vcn drg-attachment "$vcn"); do
    tentar network drg-attachment delete --drg-attachment-id "$id" --force
  done
  for id in $(ids_da_vcn dhcp-options "$vcn"); do
    [ "$id" != "$ddhcp" ] && tentar network dhcp-options delete --dhcp-id "$id" --force
  done
  tentar network vcn delete --vcn-id "$vcn" --force || ok=1
  return $ok
}

# ---------------------------------------------------------------- execução
processar() { # <título> <coletor> <apagador>
  local titulo=$1 coletor=$2 apagador=$3 item
  echo
  echo "== $titulo =="
  "$coletor"
  if [ ${#ITENS[@]} -eq 0 ]; then echo "  nada encontrado"; return; fi
  for item in "${ITENS[@]}"; do echo "  - ${item#*$'\t'}"; done
  TOTAL=$((TOTAL + ${#ITENS[@]}))
  [ "$EXECUTAR" = 1 ] || return
  if ! confirmar "Apagar estes ${#ITENS[@]} item(ns)?"; then echo "  pulado"; return; fi
  for item in "${ITENS[@]}"; do
    if "$apagador" "${item%%$'\t'*}"; then
      echo "  apagado: ${item#*$'\t'}"; APAGADOS=$((APAGADOS + 1))
    else
      FALHAS=$((FALHAS + 1))
    fi
  done
}

processar "Instâncias paradas (STOPPED)"            coletar_instancias   apagar_instancia
processar "Block volumes não anexados"              coletar_volumes      apagar_volume
processar "Boot volumes não anexados"               coletar_boot_volumes apagar_boot_volume
processar "Backups de block volume"                 coletar_backups      apagar_backup
processar "Backups de boot volume"                  coletar_boot_backups apagar_boot_backup
processar "IPs públicos reservados sem uso"         coletar_ips          apagar_ip
processar "VCNs sem nenhuma VNIC (e tudo dentro delas)" coletar_vcns     apagar_vcn

echo
if [ "$EXECUTAR" = 1 ]; then
  echo ">> Encontrados: $TOTAL | apagados: $APAGADOS | falhas: $FALHAS"
  echo ">> Terminar instâncias leva alguns minutos. Rode de novo depois para pegar as VCNs que elas liberarem."
else
  echo ">> Encontrados: $TOTAL item(ns) sem uso. Nada foi apagado."
  echo ">> Para apagar: bash $0 --executar"
fi
