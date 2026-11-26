#!/usr/bin/env bash
# Cria a VM Always Free (Ampere A1) da Oracle e deixa as calculadoras no ar, sem SSH manual.
# Rode no OCI Cloud Shell (Console → ícone ">_" no topo), que já vem autenticado e com oci + jq.
#
# Uso:
#   bash criar-instancia-oci.sh                         # pergunta subdomínio e token do DuckDNS
#   bash criar-instancia-oci.sh --insistir              # repete a cada 2 min se der "Out of host capacity"
# Opções:
#   --duckdns <subdominio>   subdomínio do DuckDNS, sem .duckdns.org (ou variável DUCKDNS_SUBDOMINIO)
#   --duckdns-token <token>  token do DuckDNS (ou variável DUCKDNS_TOKEN; se faltar, é pedido sem eco)
#   --ssh-pub <arquivo>      chave pública extra para autorizar (ex.: a do seu Windows)
#   --ocpus <n>              padrão 1   (Always Free: 2 OCPUs no total, somando todas as A1)
#   --memoria <GB>           padrão 6   (Always Free: 12 GB no total)
#   --regiao <nome>          padrão sa-saopaulo-1 (precisa ser a região "home" da conta)
#   --compartimento <ocid>   padrão: raiz da tenancy
#   --branch <nome>          branch do repositório que a VM vai usar (padrão: main)
#   --insistir               não desiste quando falta capacidade; tenta de novo a cada 2 minutos
#
# O que ele faz:
#   1. Cria (ou reaproveita) a rede: VCN, internet gateway, sub-rede pública, portas 22/80/443.
#   2. Cria a VM VM.Standard.A1.Flex com Ubuntu 24.04, tentando todos os availability domains.
#   3. Aponta o DuckDNS para o IP público.
#   4. No primeiro boot (cloud-init), a VM roda o setup-vps.sh, gera o infra/.env, sobe o
#      docker compose (HTTPS + calculadoras) e agenda o cron do DuckDNS e da atualização semanal.
#   5. Mostra os Secrets do Streamlit e salva tudo em ~/simulador-rtc-credenciais.txt (só no Cloud Shell).
set -uo pipefail

NOME="simulador-rtc"
REGIAO="sa-saopaulo-1"
OCPUS=1
MEMORIA=6
BOOT_GB=50
SHAPE="VM.Standard.A1.Flex"
COMPARTIMENTO=""
TENANCY="${OCI_TENANCY:-}"
DUCK_SUB="${DUCKDNS_SUBDOMINIO:-}"
DUCK_TOKEN="${DUCKDNS_TOKEN:-}"
SSH_PUB_EXTRA=""
REPO_URL="https://github.com/pauloavm/simulador-rtc-simples.git"
BRANCH="main"
INSISTIR=0
CRED="$HOME/simulador-rtc-credenciais.txt"

while [ $# -gt 0 ]; do
  case "$1" in
    --duckdns) DUCK_SUB="$2"; shift ;;
    --duckdns-token) DUCK_TOKEN="$2"; shift ;;
    --ssh-pub) SSH_PUB_EXTRA="$2"; shift ;;
    --ocpus) OCPUS="$2"; shift ;;
    --memoria) MEMORIA="$2"; shift ;;
    --regiao) REGIAO="$2"; shift ;;
    --compartimento) COMPARTIMENTO="$2"; shift ;;
    --tenancy) TENANCY="$2"; shift ;;
    --branch) BRANCH="$2"; shift ;;
    --insistir) INSISTIR=1 ;;
    -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; exit 2 ;;
  esac
  shift
done

erro() { echo "ERRO: $*" >&2; exit 1; }
passo() { echo; echo ">> $*"; }
o() { oci --region "$REGIAO" "$@"; }

command -v oci >/dev/null || erro "oci CLI não encontrada. Rode no OCI Cloud Shell."
command -v jq >/dev/null || erro "jq não encontrado."
if [ -z "$TENANCY" ] && [ -f "$HOME/.oci/config" ]; then
  TENANCY=$(awk -F= '/^tenancy/{gsub(/ /,"",$2); print $2; exit}' "$HOME/.oci/config")
fi
[ -n "$TENANCY" ] || erro "não achei o OCID da tenancy. Passe --tenancy ocid1.tenancy..."
COMPARTIMENTO="${COMPARTIMENTO:-$TENANCY}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# ------------------------------------------------------------------ verificações
passo "Verificando a conta (região $REGIAO)"
HOME_REGION=$(o iam region-subscription list --tenancy-id "$TENANCY" \
  | jq -r '.data[] | select(."is-home-region") | ."region-name"') || erro "não consegui ler as regiões da conta."
if [ "$HOME_REGION" != "$REGIAO" ]; then
  erro "a região home da conta é $HOME_REGION. Recursos Always Free só são gratuitos na região home.
       Rode de novo com --regiao $HOME_REGION (e ajuste o console para essa região)."
fi

# Instância já existe? Então só mostra os dados (não recria nada).
EXISTENTE=$(o compute instance list --compartment-id "$COMPARTIMENTO" --display-name "$NOME" --all \
  | jq -r '.data[]? | select(."lifecycle-state" | IN("TERMINATED","TERMINATING") | not) | .id' | head -1)
if [ -n "$EXISTENTE" ]; then
  IP=$(o compute instance list-vnics --instance-id "$EXISTENTE" | jq -r '.data[0]."public-ip" // empty')
  echo "A instância '$NOME' já existe (IP ${IP:-?}). Nada foi criado."
  [ -f "$CRED" ] && echo "Dados salvos anteriormente: cat $CRED"
  echo "Para recriar do zero, termine a instância (ou rode limpar-oci.sh) e execute este script de novo."
  exit 0
fi

# Cota Always Free da Ampere A1: soma o que já existe na tenancy.
read -r USO_OCPU USO_MEM < <(
  o compute instance list --compartment-id "$TENANCY" --all \
  | jq -r --arg s "$SHAPE" '[.data[]? | select(.shape == $s and (."lifecycle-state" | IN("TERMINATED","TERMINATING") | not))]
        | "\(map(."shape-config".ocpus) | add // 0) \(map(."shape-config"."memory-in-gbs") | add // 0)"')
echo "   A1 já em uso na raiz: ${USO_OCPU:-0} OCPU / ${USO_MEM:-0} GB. Esta VM: $OCPUS OCPU / $MEMORIA GB."
if awk -v a="${USO_OCPU:-0}" -v b="$OCPUS" -v c="${USO_MEM:-0}" -v d="$MEMORIA" 'BEGIN{exit !((a+b)>2 || (c+d)>12)}'; then
  erro "passaria do limite Always Free (2 OCPUs / 12 GB). Termine outras instâncias A1 ou reduza --ocpus/--memoria."
fi

# ------------------------------------------------------------------ entradas
[[ "$DUCK_SUB" =~ ^[a-z0-9-]+$ ]] || read -r -p "Subdomínio do DuckDNS (sem .duckdns.org): " DUCK_SUB </dev/tty
DUCK_SUB="${DUCK_SUB%.duckdns.org}"
[[ "$DUCK_SUB" =~ ^[a-z0-9-]+$ ]] || erro "subdomínio inválido: '$DUCK_SUB'. Crie um em duckdns.org."
if [ -z "$DUCK_TOKEN" ]; then read -r -s -p "Token do DuckDNS (não aparece na tela): " DUCK_TOKEN </dev/tty; echo; fi
[[ "$DUCK_TOKEN" =~ ^[0-9a-f-]{36}$ ]] || erro "token do DuckDNS com formato inesperado (esperado: UUID)."
DOMINIO="$DUCK_SUB.duckdns.org"
API_KEY=$(openssl rand -hex 32)

# Chaves SSH: a do Cloud Shell (gerada se faltar) + uma extra opcional.
[ -f "$HOME/.ssh/id_ed25519.pub" ] || ssh-keygen -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519" -C "cloudshell" -q
cat "$HOME/.ssh/id_ed25519.pub" > "$TMP/chaves.pub"
if [ -n "$SSH_PUB_EXTRA" ]; then
  [ -f "$SSH_PUB_EXTRA" ] || erro "arquivo de chave não encontrado: $SSH_PUB_EXTRA"
  cat "$SSH_PUB_EXTRA" >> "$TMP/chaves.pub"
fi
grep -q '^ssh-' "$TMP/chaves.pub" 2>/dev/null || erro "nenhuma chave SSH pública válida (ssh-keygen falhou?)."

# ------------------------------------------------------------------ rede
passo "Rede"
id_por_nome() { # <comando list...>  → OCID do recurso disponível com display-name $NOME_REDE
  o "$@" --all | jq -r --arg n "$NOME_REDE" \
    '.data[]? | select(."display-name" == $n and ."lifecycle-state" == "AVAILABLE") | .id' | head -1
}

NOME_REDE="$NOME-vcn"
VCN=$(id_por_nome network vcn list --compartment-id "$COMPARTIMENTO")
if [ -z "$VCN" ]; then
  VCN=$(o network vcn create --compartment-id "$COMPARTIMENTO" --display-name "$NOME_REDE" \
    --cidr-blocks '["10.0.0.0/16"]' --dns-label simuladorrtc --wait-for-state AVAILABLE \
    | jq -r '.data.id') || erro "falha ao criar a VCN."
  echo "   VCN criada"
else
  echo "   VCN existente reaproveitada"
fi
VCN_JSON=$(o network vcn get --vcn-id "$VCN")
RT=$(jq -r '.data."default-route-table-id"' <<<"$VCN_JSON")
SL=$(jq -r '.data."default-security-list-id"' <<<"$VCN_JSON")

NOME_REDE="$NOME-igw"
IGW=$(id_por_nome network internet-gateway list --compartment-id "$COMPARTIMENTO" --vcn-id "$VCN")
if [ -z "$IGW" ]; then
  IGW=$(o network internet-gateway create --compartment-id "$COMPARTIMENTO" --vcn-id "$VCN" \
    --display-name "$NOME_REDE" --is-enabled true --wait-for-state AVAILABLE | jq -r '.data.id') \
    || erro "falha ao criar o internet gateway."
  echo "   Internet gateway criado"
fi

o network route-table update --rt-id "$RT" --force \
  --route-rules "[{\"destination\":\"0.0.0.0/0\",\"destinationType\":\"CIDR_BLOCK\",\"networkEntityId\":\"$IGW\"}]" \
  >/dev/null || erro "falha ao configurar a rota para a internet."
echo "   Rota 0.0.0.0/0 → internet gateway"

tcp() { printf '{"source":"0.0.0.0/0","protocol":"6","isStateless":false,"tcpOptions":{"destinationPortRange":{"min":%s,"max":%s}}}' "$1" "$1"; }
REGRAS="[$(tcp 22),$(tcp 80),$(tcp 443),
 {\"source\":\"0.0.0.0/0\",\"protocol\":\"1\",\"isStateless\":false,\"icmpOptions\":{\"type\":3,\"code\":4}},
 {\"source\":\"10.0.0.0/16\",\"protocol\":\"1\",\"isStateless\":false,\"icmpOptions\":{\"type\":3}}]"
o network security-list update --security-list-id "$SL" --ingress-security-rules "$REGRAS" --force >/dev/null \
  || erro "falha ao abrir as portas na security list."
echo "   Portas 22, 80 e 443 liberadas"

NOME_REDE="$NOME-publica"
SUBNET=$(id_por_nome network subnet list --compartment-id "$COMPARTIMENTO" --vcn-id "$VCN")
if [ -z "$SUBNET" ]; then
  SUBNET=$(o network subnet create --compartment-id "$COMPARTIMENTO" --vcn-id "$VCN" --display-name "$NOME_REDE" \
    --cidr-block 10.0.0.0/24 --dns-label publica --route-table-id "$RT" --security-list-ids "[\"$SL\"]" \
    --wait-for-state AVAILABLE | jq -r '.data.id') || erro "falha ao criar a sub-rede."
  echo "   Sub-rede pública criada"
fi

# ------------------------------------------------------------------ imagem
passo "Imagem Ubuntu 24.04 (ARM)"
IMAGEM=$(o compute image list --compartment-id "$TENANCY" --operating-system "Canonical Ubuntu" \
  --operating-system-version "24.04" --shape "$SHAPE" --sort-by TIMECREATED --sort-order DESC --all \
  | jq -r '[.data[]? | select(."display-name" | test("Minimal") | not)][0].id // empty')
[ -n "$IMAGEM" ] || erro "não encontrei imagem Ubuntu 24.04 compatível com $SHAPE."
echo "   $(o compute image get --image-id "$IMAGEM" | jq -r '.data."display-name"')"

# ------------------------------------------------------------------ cloud-init
# Script executado como root no primeiro boot da VM. Os valores entram já escapados (printf %q).
{
  echo '#!/bin/bash'
  printf 'DOMINIO=%q\nAPI_KEY=%q\nDUCK_SUB=%q\nDUCK_TOKEN=%q\nREPO_URL=%q\nBRANCH=%q\n' \
    "$DOMINIO" "$API_KEY" "$DUCK_SUB" "$DUCK_TOKEN" "$REPO_URL" "$BRANCH"
  cat <<'CLOUDINIT'
exec > /var/log/simulador-setup.log 2>&1
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
U=ubuntu
H=/home/$U
REPO=$H/simulador-rtc-simples

# DuckDNS: script fora do repositório (o token não fica em arquivo versionado)
cat > $H/duckdns.sh <<EOF
#!/usr/bin/env bash
curl -fsS "https://www.duckdns.org/update?domains=$DUCK_SUB&token=$DUCK_TOKEN&ip=" -o /dev/null
EOF
chmod 700 $H/duckdns.sh && chown $U:$U $H/duckdns.sh
sudo -u $U bash $H/duckdns.sh || true

# No primeiro boot o unattended-upgrades segura o lock do apt: espera em vez de falhar,
# e evita o diálogo do needrestart (o setup-vps.sh roda apt via sudo, que descarta variáveis).
echo 'DPkg::Lock::Timeout "900";' > /etc/apt/apt.conf.d/99espera-lock
mkdir -p /etc/needrestart/conf.d && echo "\$nrconf{restart} = 'a';" > /etc/needrestart/conf.d/99auto.conf

apt-get update -y && apt-get install -y git
sudo -u $U git clone --branch "$BRANCH" "$REPO_URL" "$REPO"
sudo -u $U -H bash "$REPO/infra/oracle/setup-vps.sh"     # docker, iptables 80/443, swap

cat > "$REPO/infra/.env" <<EOF
DOMINIO=$DOMINIO
API_KEY=$API_KEY
REPO_REF=main
REPO_REF_SIMPLES=main
EOF
chmod 600 "$REPO/infra/.env" && chown $U:$U "$REPO/infra/.env"

cd "$REPO/infra" && docker compose up -d --build

( crontab -u $U -l 2>/dev/null | grep -v -e duckdns.sh -e atualizar.sh
  echo "*/30 * * * * bash $H/duckdns.sh"
  echo "0 4 * * 1 bash $REPO/infra/oracle/atualizar.sh >> $H/atualizar.log 2>&1"
) | crontab -u $U -

touch /var/lib/simulador-pronto
echo "PRONTO"
CLOUDINIT
} > "$TMP/cloud-init.sh"

# ------------------------------------------------------------------ instância
passo "Criando a instância $SHAPE ($OCPUS OCPU, $MEMORIA GB)"
mapfile -t ADS < <(o iam availability-domain list --compartment-id "$TENANCY" | jq -r '.data[]?.name')
[ ${#ADS[@]} -gt 0 ] || erro "não consegui listar os availability domains."

INSTANCIA=""
while [ -z "$INSTANCIA" ]; do
  for AD in "${ADS[@]}"; do
    echo "   Tentando $AD..."
    if SAIDA=$(o compute instance launch --availability-domain "$AD" --compartment-id "$COMPARTIMENTO" \
        --display-name "$NOME" --shape "$SHAPE" \
        --shape-config "{\"ocpus\":$OCPUS,\"memoryInGBs\":$MEMORIA}" \
        --image-id "$IMAGEM" --boot-volume-size-in-gbs "$BOOT_GB" \
        --subnet-id "$SUBNET" --assign-public-ip true \
        --ssh-authorized-keys-file "$TMP/chaves.pub" --user-data-file "$TMP/cloud-init.sh" \
        --wait-for-state RUNNING 2>"$TMP/erro"); then
      INSTANCIA=$(jq -r '.data.id' <<<"$SAIDA")
      break
    fi
    if grep -qi "capacity" "$TMP/erro"; then
      echo "   Sem capacidade em $AD."
    else
      cat "$TMP/erro" >&2
      erro "a criação da instância falhou (veja a mensagem acima)."
    fi
  done
  if [ -z "$INSTANCIA" ]; then
    [ "$INSISTIR" = 1 ] || erro "nenhum availability domain tem capacidade agora. Tente mais tarde ou use --insistir."
    echo "   Nova tentativa em 2 minutos (Ctrl+C para parar)..."
    sleep 120
  fi
done

IP=$(o compute instance list-vnics --instance-id "$INSTANCIA" | jq -r '.data[0]."public-ip"')
echo "   Instância RUNNING, IP público $IP"

passo "Apontando $DOMINIO para $IP"
if curl -fsS "https://www.duckdns.org/update?domains=$DUCK_SUB&token=$DUCK_TOKEN&ip=$IP" | grep -q OK; then
  echo "   DuckDNS atualizado"
else
  echo "   ! o DuckDNS não confirmou. A própria VM tenta de novo no boot e a cada 30 min."
fi

# ------------------------------------------------------------------ resumo
umask 077
cat > "$CRED" <<EOF
# Simulador RTC — dados da VM Oracle (gerado em $(date '+%Y-%m-%d %H:%M'))
IP=$IP
DOMINIO=$DOMINIO
API_KEY=$API_KEY
INSTANCIA=$INSTANCIA

# Streamlit Cloud → app → Settings → Secrets:
MODO_DEMO = false
URL_REGIME_REGULAR = "https://$DOMINIO/regular/api"
URL_SIMPLES = "https://$DOMINIO/simples/api"
API_KEY = "$API_KEY"
EOF

cat <<EOF

============================================================
 VM criada. O build das calculadoras roda agora na VM e leva
 cerca de 15 a 25 minutos (Maven no ARM).

 Acompanhar:   ssh ubuntu@$IP 'tail -f /var/log/simulador-setup.log'
               (termina com a linha PRONTO)
 Testar:       curl -H "X-API-Key: $API_KEY" https://$DOMINIO/simples/api/versao

 Secrets para o Streamlit Cloud (app → Settings → Secrets):

MODO_DEMO = false
URL_REGIME_REGULAR = "https://$DOMINIO/regular/api"
URL_SIMPLES = "https://$DOMINIO/simples/api"
API_KEY = "$API_KEY"

 Tudo isso ficou salvo em $CRED (só no seu Cloud Shell).
 SSH do Windows: baixe ~/.ssh/id_ed25519 pelo menu do Cloud Shell
 ou rode este script com --ssh-pub <sua-chave.pub>.
============================================================
EOF
