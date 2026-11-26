# Deploy gratuito: Oracle Cloud Always Free + Streamlit Community Cloud

Custo total: R$ 0. O app roda no Streamlit Community Cloud. As duas calculadoras oficiais rodam numa VM
Ampere A1 (ARM) do Always Free da Oracle. O HTTPS sai do Let's Encrypt, e o domínio vem do DuckDNS.

```
Navegador → Streamlit Cloud (app.py) ──HTTPS + X-API-Key──► Oracle VM: Caddy → calculadoras :8080 / :8082
```

## Antes de começar: limites atuais do Always Free (nov/2026)

- **Ampere A1 (ARM):** desde 18/08/2026, o Always Free foi reduzido para **2 OCPUs e 12 GB de RAM** no total
  (antes: 4 OCPUs e 24 GB). As duas calculadoras usam cerca de 2 GB, então sobra bastante espaço.
- **Instância ociosa pode ser recuperada:** a Oracle pode recuperar instâncias Always Free consideradas ociosas
  (uso de CPU, rede e memória muito baixo durante 7 dias). Uma API pouco acessada corre esse risco.
  Para reduzir o risco: (a) agende o `atualizar.sh` semanal, que gera carga; (b) a comunidade relata que
  converter a conta para *Pay As You Go* evita a recuperação e mantém os recursos gratuitos. Se fizer isso,
  crie um **alerta de orçamento de R$ 1** e não passe de 2 OCPUs / 12 GB, senão a Oracle cobra o excedente.
- **"Out of host capacity"** ao criar a VM é comum: tente outro *availability domain* ou outro horário.
- **Plano B sem VPS:** o app funciona em **modo demonstração** sem a API. Para o portfólio, isso basta.

## 0. (Opcional) Limpar recursos sem uso

Sobras de testes antigos (instâncias paradas, volumes soltos, IPs reservados, VCNs vazias) ocupam cota do
Always Free. No **Cloud Shell** (ícone `>_` no topo do console), com a região São Paulo:

```bash
git clone https://github.com/pauloavm/simulador-rtc-simples.git
bash simulador-rtc-simples/infra/oracle/limpar-oci.sh             # só lista, não apaga nada
bash simulador-rtc-simples/infra/oracle/limpar-oci.sh --executar  # apaga, confirmando cada categoria
```

Para proteger um recurso, adicione a ele a *freeform tag* `manter` (qualquer valor).

## Atalho: passos 1, 2 e 4 a 6 com um script

Crie antes o subdomínio no DuckDNS (passo 3). Depois, no **Cloud Shell**:

```bash
git clone https://github.com/pauloavm/simulador-rtc-simples.git
bash simulador-rtc-simples/infra/oracle/criar-instancia-oci.sh --insistir
```

O script cria a rede e a VM A1 (1 OCPU, 6 GB), aponta o DuckDNS, e a VM se configura sozinha no primeiro boot
(Docker, `.env` com chave gerada, `docker compose up`, cron). No fim ele mostra os Secrets do passo 7 e salva tudo
em `~/simulador-rtc-credenciais.txt`. `--insistir` repete a cada 2 min enquanto houver "Out of host capacity".
Opções: `bash criar-instancia-oci.sh --help`. Se usar o atalho, pule para o passo 7.

## 1. Criar a VM

1. Console da Oracle → **Compute → Instances → Create instance**.
2. **Image:** Canonical Ubuntu 24.04. **Shape:** Ampere → `VM.Standard.A1.Flex`, **1 OCPU e 6 GB**
   (deixa metade da cota livre). Confirme que aparece o selo *Always Free-eligible*.
3. **Networking:** VCN padrão, sub-rede pública, *Assign a public IPv4 address* ativado.
4. **SSH keys:** gere o par na tela e baixe a chave privada, ou cole a sua chave pública.
5. **Create**. Anote o IP público.

## 2. Abrir as portas 80 e 443 na rede da Oracle

**Networking → Virtual cloud networks →** sua VCN → **Security Lists → Default Security List →
Add Ingress Rules**: Source CIDR `0.0.0.0/0`, protocolo TCP, *Destination port* `80`. Repita para `443`.

## 3. Domínio gratuito no DuckDNS

1. Entre em duckdns.org com sua conta do GitHub ou Google.
2. Crie um subdomínio (ex.: `simulador-rtc`) e informe o IP público da VM.
3. Anote o **token**. O domínio final será `simulador-rtc.duckdns.org`.

## 4. Preparar a VM

No PowerShell do Windows:

```powershell
ssh -i $HOME\.ssh\oracle.key ubuntu@<IP-PUBLICO>
```

Na VM:

```bash
git clone https://github.com/pauloavm/simulador-rtc-simples.git
bash simulador-rtc-simples/infra/oracle/setup-vps.sh
exit   # saia e entre de novo para o grupo docker valer
```

## 5. Subir as calculadoras

```bash
cd ~/simulador-rtc-simples/infra
cp .env.example .env
nano .env        # DOMINIO=simulador-rtc.duckdns.org e uma API_KEY longa
                 # gere a chave com:  openssl rand -hex 32
docker compose up -d --build   # 1º build: 10 a 20 min no ARM
docker compose logs -f regime-regular   # Ctrl+C quando aparecer "Started"
```

Teste de fora (no PowerShell):

```powershell
curl.exe -H "X-API-Key: <sua-chave>" https://simulador-rtc.duckdns.org/simples/api/versao
curl.exe https://simulador-rtc.duckdns.org/simples/api/versao    # deve responder 401
```

## 6. Agendar manutenção (cron)

```bash
crontab -e
```

```
*/30 * * * * bash ~/simulador-rtc-simples/infra/oracle/duckdns.sh
0 4 * * 1    bash ~/simulador-rtc-simples/infra/oracle/atualizar.sh >> ~/atualizar.log 2>&1
```

Edite antes `infra/oracle/duckdns.sh` com o subdomínio e o token.

## 7. Ligar o app à API

No Streamlit Cloud: **app → Settings → Secrets**:

```toml
MODO_DEMO = false
URL_REGIME_REGULAR = "https://simulador-rtc.duckdns.org/regular/api"
URL_SIMPLES = "https://simulador-rtc.duckdns.org/simples/api"
API_KEY = "<a mesma chave do .env>"
```

Recomendação: deixe o app **público em modo demo** (portfólio) e crie um **segundo app, privado**,
com a API ligada. O plano gratuito permite um app privado.

## Problemas comuns

| Sintoma | Causa provável | Solução |
| --- | --- | --- |
| `curl` não conecta | Porta fechada | Confira o passo 2 e o `setup-vps.sh` (iptables) |
| Caddy sem certificado | DNS ainda não aponta para o IP | `nslookup seu-subdominio.duckdns.org`; espere alguns minutos |
| Build para no `flyway:migrate` | Mudança nos scripts da Receita | Fixe `REPO_REF` numa tag anterior no `.env` |
| Itens com `REG-011` no app | NCM não vinculada à cClassTrib | Corrija a classificação no CSV |
| App diz "HTTP 422" | Payload fora do contrato da API | Compare com o Swagger em `/regular/api/swagger-ui.html` |
