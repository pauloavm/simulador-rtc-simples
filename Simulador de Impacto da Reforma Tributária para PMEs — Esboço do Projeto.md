# Simulador de Impacto da Reforma Tributária para PMEs — Esboço do Projeto

Nov 26, 2026 · @Paulo Munhoz

## Visão geral

O projeto é um app Streamlit que responde à pergunta que toda empresa do Simples Nacional terá a cada semestre a partir de 2027: **vale mais manter IBS e CBS dentro do DAS ou apurar esses dois tributos pelo regime regular (o "regime híbrido")?** O cálculo usa as calculadoras oficiais publicadas pela Receita Federal no GitHub (licença MIT).

**Problema.** A LC 214/2025 (art. 41, § 3º) permite ao optante do Simples apurar IBS e CBS pelo regime regular, mantendo os demais tributos no DAS. A escolha muda duas coisas: quanto a empresa paga e quanto crédito ela transfere ao cliente PJ. Dentro do Simples, o crédito do cliente fica limitado ao valor recolhido no DAS; no regime regular, o cliente se credita do IBS/CBS destacado na nota, e a própria empresa passa a tomar crédito sobre suas compras. A opção não é automaticamente vantajosa, e a conta depende do mix de clientes B2B/B2C e da estrutura de custos.

**Público.**

- Contadores e escritórios contábeis que precisam recomendar a opção semestral a dezenas de clientes.
- Donos de PMEs do Simples que vendem para empresas do regime regular.
- Recrutadores e gestores de dados que avaliam o seu portfólio.

**Proposta de valor.** Upload de uma planilha de vendas e compras, e em menos de um minuto: carga tributária nos dois cenários, crédito transferido ao cliente, ponto de equilíbrio do percentual de vendas B2B e um relatório exportável. Tudo calculado pelo motor oficial, com memória de cálculo.

**Escopo do MVP (versão 0.1).**

1. Entrada por CSV/Excel em layout padrão (vendas e compras por mês, NCM/NBS, valor, tipo de cliente) ou por formulário manual.
2. Cenário A, Simples integral: IBS/CBS via API `calculadora-rtc-simples-nacional`.
3. Cenário B, híbrido: débito e crédito de IBS/CBS via API `calculadora-rtc-regime-regular`.
4. Comparativo com KPIs, gráficos e ponto de equilíbrio B2B.
5. Exportação do resultado em Excel e PDF.
6. Modo demonstração com dados fictícios e respostas da API em cache, para o app funcionar mesmo com a API desligada.

**Fora do MVP:** leitura de XML de NF-e/NFS-e, multiempresa, login e integração com ERP (ficam no roadmap).

**Aviso legal obrigatório no app.** O simulador é uma ferramenta de apoio à decisão e não substitui análise contábil ou jurídica. As calculadoras oficiais ainda estão em fase piloto/beta, e as tabelas (cClassTrib, alíquotas) mudam com frequência. Exiba a versão da base usada em cada simulação (endpoint `/versao`).

## Arquitetura

O app Python fica no Streamlit Community Cloud e as calculadoras Java ficam numa VPS, porque o Streamlit Cloud só executa Python. O cache em JSON faz o app público funcionar em modo demo mesmo quando a API está desligada.

&#91;embedded content: arquitetura · app no Streamlit Cloud, calculadoras numa VPS\]

Cada `git push` republica o app. A VPS reconstrói as imagens a partir do GitHub da Receita quando as tabelas oficiais mudam. O Caddy é a única porta pública da API e recusa chamadas sem a chave.

## Estrutura do repositório e stack

Um único repositório público (`pauloavm/simulador-rtc-simples`) reúne o app, a infraestrutura da API e a documentação. Os dados seguem as camadas bronze/silver/gold, o que deixa a arquitetura medalhão visível para quem avaliar o portfólio.

```text
simulador-rtc-simples/
├── app.py                      # página inicial do Streamlit
├── pages/
│   ├── 1_Entrada_de_dados.py
│   ├── 2_Comparativo.py
│   └── 3_Metodologia_e_licenca.py
├── src/simulador/
│   ├── __init__.py
│   ├── config.py               # URLs, timeouts, modo demo
│   ├── client.py               # cliente HTTP das duas calculadoras
│   ├── ingest.py               # bronze → silver (validação do CSV)
│   ├── cenarios.py             # silver → gold (cenários A e B)
│   ├── metricas.py             # KPIs e ponto de equilíbrio
│   └── exportar.py             # Excel e PDF
├── data/
│   ├── exemplo_empresa.csv     # dados fictícios para o modo demo
│   └── cache_api/              # respostas da API salvas (JSON)
├── tests/
│   ├── test_ingest.py
│   └── test_cenarios.py
├── infra/
│   ├── docker-compose.yml      # as duas calculadoras + proxy HTTPS
│   ├── Dockerfile.calculadora
│   └── Caddyfile
├── .streamlit/
│   └── config.toml             # tema
├── .github/workflows/ci.yml    # testes a cada push
├── requirements.txt
├── LICENSE                     # PolyForm Noncommercial 1.0.0
├── COMMERCIAL-LICENSE.md       # como contratar o uso comercial
├── NOTICE                      # créditos à Receita Federal (MIT)
├── CLA.md                      # acordo de contribuição
└── README.md
```

| Camada | Tecnologia | Por quê |
| --- | --- | --- |
| Interface | Streamlit 1.x, Plotly | Deploy gratuito e rápido; você já domina |
| Dados | pandas, DuckDB, pydantic | Validação do layout e SQL local nas camadas |
| Cliente da API | httpx com retry (tenacity) | Timeouts e novas tentativas quando a API acorda |
| Motor de cálculo | Calculadoras oficiais (Java + Spring Boot) | Resultado com base legal e memória de cálculo |
| Infra da API | Docker Compose + Caddy em VPS | Java não roda no Streamlit Community Cloud |
| Exportação | openpyxl, reportlab | Relatório para o contador anexar |
| Qualidade | pytest, ruff, GitHub Actions | Selo de CI verde no README |

## Lógica do simulador

O simulador compara só o que muda entre os cenários: IBS/CBS a pagar e crédito entregue ao cliente. Os outros tributos do DAS (IRPJ, CSLL, contribuições previdenciárias etc.) ficam iguais nas duas opções e saem da comparação, o que simplifica muito o MVP. A simulação é feita por semestre, porque a opção é semestral.

### Entrada (layout do CSV)

| Coluna | Tipo | Exemplo | Uso |
| --- | --- | --- | --- |
| `competencia` | data (AAAA-MM) | 2027-07 | Agrupa por mês e define o ano do fato gerador |
| `tipo` | `venda` ou `compra` | venda | Débito ou crédito |
| `ncm_nbs` | texto | 1.0101.11.00 | Classificação enviada à calculadora |
| `cclasstrib` | texto (opcional) | 000001 | Tratamento tributário; validado contra `/dados-abertos` |
| `valor` | decimal (R$) | 12500.00 | Base de cálculo |
| `uf`, `municipio_ibge` | texto | SP, 3547809 | Local da operação (alíquotas de IBS) |
| `cliente_regime` | `regular`, `simples` ou `pf` | regular | Define quem aproveita crédito |

Parâmetros na tela: semestre simulado, anexo do Simples, receita bruta dos últimos 12 meses (RBT12) e a premissa θ (quanto do ganho de crédito do cliente a empresa consegue capturar em preço; padrão 50%).

### Cenário A: Simples integral

Cada venda vai para a API do Simples Nacional, que devolve a parcela de IBS/CBS recolhida no DAS. Esse mesmo valor é o teto do crédito que o cliente do regime regular pode tomar. A empresa não toma crédito sobre compras.

```latex
Imposto_A = \sum_{vendas} IBSCBS^{DAS}_i \qquad Credito\_cliente_A = \sum_{vendas\ regular} IBSCBS^{DAS}_i
```

### Cenário B: híbrido (IBS/CBS pelo regime regular)

Cada venda e cada compra vão para a API do regime regular. As vendas geram débito; as compras tributadas geram crédito. O cliente do regime regular se credita do valor destacado na nota.

```latex
Imposto_B = \max\left(0,\ \sum_{vendas} Debito_i - \sum_{compras} Credito_j\right) \qquad Credito\_cliente_B = \sum_{vendas\ regular} Debito_i
```

Saldo credor (crédito maior que débito) aparece como "crédito acumulado", sem tratar ressarcimento no MVP. Lembre na tela que quem pede ressarcimento fica sujeito às travas de retorno ao regime unificado previstas na LC 214.

### Métricas de saída

```latex
Vantagem_B = (Imposto_A - Imposto_B) + \theta \cdot (Credito\_cliente_B - Credito\_cliente_A)
```

- **Vantagem\_B** em R$ por semestre: positivo indica o híbrido; negativo indica o Simples integral.
- **Carga efetiva de IBS/CBS** em cada cenário, como % do faturamento.
- **Crédito adicional entregue a clientes B2B**, que é o argumento comercial do híbrido.
- **Ponto de equilíbrio B2B:** percentual de vendas a clientes do regime regular em que Vantagem\_B = 0, calculado reescalando o mix de clientes. Mostre esse valor numa curva, pois é o gráfico mais útil para o contador.
- **Sensibilidade a θ:** um controle deslizante de 0% a 100% que recalcula tudo sem chamar a API de novo (os resultados por item ficam em cache).

Os valores por item vêm sempre da API, nunca de alíquotas fixas no código. Assim as regras de transição de cada ano e as reduções por cClassTrib seguem a base oficial.

## Passo a passo 1: ambiente local no Windows

O objetivo desta etapa é ver o app rodando em `localhost:8501` no modo demo, antes de qualquer infraestrutura.

1. **Instale as ferramentas:** Python 3.12, Git, VS Code e Docker Desktop (com o backend WSL 2 ativado; ele será usado no passo 2).
2. **Crie o repositório no GitHub** como público, com o nome `simulador-rtc-simples`, sem licença automática (ela será adicionada à mão na seção de licenciamento).
3. **Clone e crie o ambiente virtual** no PowerShell:

```powershell
cd $HOME\projetos
git clone https://github.com/pauloavm/simulador-rtc-simples.git
cd simulador-rtc-simples
py -3.12 -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
```

4. **Crie o `requirements.txt`** e instale:

```text
streamlit>=1.40
pandas>=2.2
duckdb>=1.1
pydantic>=2.8
httpx>=0.27
tenacity>=9.0
plotly>=5.24
openpyxl>=3.1
reportlab>=4.2
```

```powershell
pip install -r requirements.txt
pip install pytest ruff   # só para desenvolvimento
```

5. **Crie a estrutura de pastas** da seção anterior e o arquivo `data/exemplo_empresa.csv` com umas 30 linhas fictícias (6 meses, vendas e compras, mistura de clientes `regular`, `simples` e `pf`).
6. **Configure os segredos locais** em `.streamlit/secrets.toml`. Coloque esse arquivo no `.gitignore` e nunca o envie ao GitHub:

```toml
MODO_DEMO = true
URL_REGIME_REGULAR = "http://localhost:8080/api"
URL_SIMPLES = "http://localhost:8082/api"
API_KEY = "troque-por-uma-chave-longa"
```

7. **Rode o app:** `streamlit run app.py`. Com `MODO_DEMO = true`, ele lê as respostas salvas em `data/cache_api/` e não precisa da API.
8. **Primeiro commit:**

```powershell
git add .
git commit -m "feat: estrutura inicial do simulador"
git push
```

## Passo a passo 2: calculadoras oficiais em Docker

Os repositórios da Receita não trazem Dockerfile, então o projeto tem o seu próprio: ele clona o código oficial, gera a base SQLite com Flyway e empacota o JAR. Um único Dockerfile serve aos dois repositórios. A base é obrigatória: o perfil `offline` não inicia sem ela.

1. **Crie `infra/Dockerfile.calculadora`:**

```dockerfile
FROM eclipse-temurin:25-jdk AS build
ARG REPO_URL
ARG REPO_REF=main          # fixe uma tag ou commit para builds reproduzíveis
RUN apt-get update && apt-get install -y git && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone --depth 1 --branch ${REPO_REF} ${REPO_URL} .
# Gera a base SQLite. Confira o comando exato na seção "Banco de dados" do README de cada repo.
RUN ./mvnw -q flyway:migrate -Dflyway.configFiles=flyway-pro.conf
RUN ./mvnw -q clean package -DskipTests

FROM eclipse-temurin:25-jre
WORKDIR /app
COPY --from=build /src/target/*.jar app.jar
COPY --from=build /src/calculadora/db ./calculadora/db
ENV SPRING_PROFILES_ACTIVE=offline
ENV JAVA_OPTS="-Xmx512m"
ENTRYPOINT ["sh", "-c", "java $JAVA_OPTS -jar app.jar"]
```

2. **Crie `infra/docker-compose.yml`.** A porta do Simples é fixada por `SERVER_PORT`, porque o README desse repositório cita 8080 e 8082 em lugares diferentes.

```yaml
services:
  regime-regular:
    build:
      context: .
      dockerfile: Dockerfile.calculadora
      args:
        REPO_URL: https://github.com/ReceitaFederal/calculadora-rtc-regime-regular.git
    environment:
      SERVER_PORT: "8080"
    ports: ["127.0.0.1:8080:8080"]
    restart: unless-stopped

  simples:
    build:
      context: .
      dockerfile: Dockerfile.calculadora
      args:
        REPO_URL: https://github.com/ReceitaFederal/calculadora-rtc-simples-nacional.git
    environment:
      SERVER_PORT: "8082"
    ports: ["127.0.0.1:8082:8082"]
    restart: unless-stopped

  caddy:
    image: caddy:2
    ports: ["80:80", "443:443"]
    environment:
      API_KEY: ${API_KEY}
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile
      - caddy_data:/data
    depends_on: [regime-regular, simples]
    restart: unless-stopped

volumes:
  caddy_data:
```

3. **Crie `infra/Caddyfile`.** O Caddy emite o certificado HTTPS sozinho e bloqueia chamadas sem a chave:

```text
api.seudominio.com.br {
    @semchave not header X-API-Key {$API_KEY}
    respond @semchave 401

    handle_path /regular/* {
        reverse_proxy regime-regular:8080
    }
    handle_path /simples/* {
        reverse_proxy simples:8082
    }
}
```

4. **Teste localmente** (Docker Desktop aberto):

```powershell
cd infra
docker compose up --build regime-regular simples
```

Abra `http://localhost:8080/api/swagger-ui.html` e `http://localhost:8082/api/swagger-ui.html`. Use o "Try it out" com os exemplos de `docs/exemplos.md` do repositório oficial e **anote o esquema exato do corpo das requisições**: o `client.py` do passo 3 depende disso.

5. **Gere o cache do modo demo:** rode o app com `MODO_DEMO = false` apontando para `localhost`, simule o CSV de exemplo e salve as respostas em `data/cache_api/` (o `client.py` faz isso com `SALVAR_CACHE = True`). Esse cache vai para o GitHub e mantém o app público funcionando mesmo com a API fora do ar.

Se o `flyway:migrate` falhar no build, rode os passos do README manualmente dentro do contêiner (`docker run -it eclipse-temurin:25-jdk bash`) e ajuste a linha do Dockerfile. É o ponto mais frágil do projeto, porque depende de como a Receita organiza os scripts a cada versão.

## Passo a passo 3: código-base essencial

São três módulos: o cliente fala com as APIs (com cache para o modo demo), o motor transforma resultados por item em cenários, e o app só cuida da tela. **Os nomes dos campos nos payloads são ilustrativos:** substitua pelos do Swagger anotados no passo 2 antes de desligar o modo demo.

### `src/simulador/config.py`

```python
import streamlit as st

MODO_DEMO: bool = st.secrets.get("MODO_DEMO", True)
URL_REGULAR: str = st.secrets.get("URL_REGIME_REGULAR", "http://localhost:8080/api")
URL_SIMPLES: str = st.secrets.get("URL_SIMPLES", "http://localhost:8082/api")
API_KEY: str = st.secrets.get("API_KEY", "")
```

### `src/simulador/client.py`

```python
import hashlib
import json
from pathlib import Path

import httpx
from tenacity import retry, stop_after_attempt, wait_exponential

CACHE_DIR = Path("data/cache_api")
SALVAR_CACHE = False  # True só ao gerar o cache do modo demo


def _chave(endpoint: str, payload: dict) -> str:
    bruto = endpoint + json.dumps(payload, sort_keys=True, ensure_ascii=False)
    return hashlib.sha256(bruto.encode()).hexdigest()[:16]


class Calculadora:
    def __init__(self, base_url: str, api_key: str, demo: bool):
        self.base_url = base_url.rstrip("/")
        self.headers = {"X-API-Key": api_key}
        self.demo = demo

    # A API pode estar "acordando": 4 tentativas com espera crescente
    @retry(stop=stop_after_attempt(4), wait=wait_exponential(min=2, max=20))
    def _post_http(self, endpoint: str, payload: dict) -> dict:
        r = httpx.post(self.base_url + endpoint, json=payload,
                       headers=self.headers, timeout=60)
        r.raise_for_status()
        return r.json()

    def post(self, endpoint: str, payload: dict) -> dict:
        arquivo = CACHE_DIR / f"{_chave(endpoint, payload)}.json"
        if self.demo:
            return json.loads(arquivo.read_text(encoding="utf-8"))
        resposta = self._post_http(endpoint, payload)
        if SALVAR_CACHE:
            CACHE_DIR.mkdir(parents=True, exist_ok=True)
            arquivo.write_text(json.dumps(resposta, ensure_ascii=False), encoding="utf-8")
        return resposta

    def versao(self) -> dict:
        if self.demo:
            return {"versao": "cache do modo demo"}
        return httpx.get(self.base_url + "/versao", headers=self.headers, timeout=30).json()


# --- Payloads: ESQUEMA ILUSTRATIVO, ajuste conforme o Swagger ---
def payload_regular(linha) -> dict:
    return {
        "id": f"{linha.competencia}-{linha.Index}",
        "dataHoraEmissao": f"{linha.competencia}-15T12:00:00-03:00",
        "municipio": linha.municipio_ibge,
        "uf": linha.uf,
        "itens": [{
            "numero": 1,
            "ncm": linha.ncm_nbs,
            "cClassTrib": linha.cclasstrib,
            "baseCalculo": float(linha.valor),
        }],
    }


def payload_simples(linha, anexo: str, rbt12: float) -> dict:
    return {**payload_regular(linha), "anexo": anexo, "receitaBruta12Meses": rbt12}


def extrair_ibs_cbs(resposta: dict) -> float:
    """Soma IBS (UF + município) e CBS do primeiro item. Ajuste os caminhos ao JSON real."""
    trib = resposta["objetos"][0]["tribCalc"]["IBSCBS"]["gIBSCBS"]
    return float(trib["gIBSUF"]["vIBSUF"]) + float(trib["gIBSMun"]["vIBSMun"]) + float(trib["gCBS"]["vCBS"])
```

### `src/simulador/cenarios.py`

```python
import pandas as pd

from .client import (Calculadora, extrair_ibs_cbs,
                     payload_regular, payload_simples)

EP_REGULAR = "/calculadora/regime-geral"
EP_SIMPLES = "/calculadora/observabilidade/simples-nacional"


def calcular_itens(df: pd.DataFrame, regular: Calculadora, simples: Calculadora,
                   anexo: str, rbt12: float) -> pd.DataFrame:
    """Silver → gold: um valor de IBS/CBS por linha em cada cenário."""
    out = df.copy()
    out["ibscbs_regular"] = [
        extrair_ibs_cbs(regular.post(EP_REGULAR, payload_regular(l)))
        for l in df.itertuples()
    ]
    out["ibscbs_simples"] = [
        extrair_ibs_cbs(simples.post(EP_SIMPLES, payload_simples(l, anexo, rbt12)))
        if l.tipo == "venda" else 0.0
        for l in df.itertuples()
    ]
    return out


def comparar(itens: pd.DataFrame, theta: float) -> dict:
    vendas = itens[itens.tipo == "venda"]
    compras = itens[itens.tipo == "compra"]
    b2b = vendas[vendas.cliente_regime == "regular"]

    imposto_a = vendas.ibscbs_simples.sum()
    credito_cli_a = b2b.ibscbs_simples.sum()

    saldo_b = vendas.ibscbs_regular.sum() - compras.ibscbs_regular.sum()
    imposto_b = max(0.0, saldo_b)
    credito_cli_b = b2b.ibscbs_regular.sum()

    delta_imposto = imposto_a - imposto_b
    delta_credito = credito_cli_b - credito_cli_a
    vantagem_b = delta_imposto + theta * delta_credito

    # Ponto de equilíbrio: % de vendas B2B regular que zera a vantagem
    receita = vendas.valor.sum()
    credito_por_real_b2b = delta_credito / b2b.valor.sum() if len(b2b) else 0.0
    denom = theta * receita * credito_por_real_b2b
    equilibrio = (-delta_imposto / denom) if denom else None

    return {
        "imposto_a": imposto_a, "imposto_b": imposto_b,
        "credito_acumulado_b": max(0.0, -saldo_b),
        "credito_cliente_a": credito_cli_a, "credito_cliente_b": credito_cli_b,
        "vantagem_b": vantagem_b,
        "carga_a": imposto_a / receita, "carga_b": imposto_b / receita,
        "equilibrio_b2b": equilibrio if equilibrio is not None and 0 <= equilibrio <= 1 else None,
    }
```

### `app.py` (versão mínima em uma página)

```python
import pandas as pd
import plotly.express as px
import streamlit as st

from src.simulador import config
from src.simulador.cenarios import calcular_itens, comparar
from src.simulador.client import Calculadora

st.set_page_config(page_title="Simulador RTC · Simples x Híbrido", layout="wide")
st.title("Simples integral ou regime híbrido de IBS/CBS?")
st.caption("Ferramenta de apoio à decisão. Não substitui análise contábil. "
           "Cálculo pelas calculadoras oficiais da Receita Federal (fase piloto).")

regular = Calculadora(config.URL_REGULAR, config.API_KEY, config.MODO_DEMO)
simples = Calculadora(config.URL_SIMPLES, config.API_KEY, config.MODO_DEMO)

with st.sidebar:
    arquivo = st.file_uploader("Vendas e compras (CSV)", type="csv")
    anexo = st.selectbox("Anexo do Simples", ["I", "II", "III", "IV", "V"])
    rbt12 = st.number_input("RBT12 (R$)", min_value=0.0, value=1_200_000.0, step=50_000.0)
    theta = st.slider("Ganho de crédito capturado em preço (θ)", 0.0, 1.0, 0.5, 0.05)
    if config.MODO_DEMO:
        st.info("Modo demonstração: dados fictícios e respostas em cache.")

df = pd.read_csv(arquivo if arquivo else "data/exemplo_empresa.csv", dtype=str)
df["valor"] = df["valor"].astype(float)


@st.cache_data(show_spinner="Consultando as calculadoras oficiais...")
def processar(dados: pd.DataFrame, anexo: str, rbt12: float) -> pd.DataFrame:
    return calcular_itens(dados, regular, simples, anexo, rbt12)


itens = processar(df, anexo, rbt12)
r = comparar(itens, theta)  # recalcula na hora ao mover θ, sem chamar a API

c1, c2, c3, c4 = st.columns(4)
c1.metric("IBS/CBS · Simples integral", f"R$ {r['imposto_a']:,.2f}")
c2.metric("IBS/CBS · Híbrido", f"R$ {r['imposto_b']:,.2f}")
c3.metric("Crédito extra a clientes B2B", f"R$ {r['credito_cliente_b'] - r['credito_cliente_a']:,.2f}")
c4.metric("Vantagem do híbrido", f"R$ {r['vantagem_b']:,.2f}",
          delta="híbrido" if r["vantagem_b"] > 0 else "Simples integral")

if r["equilibrio_b2b"] is not None:
    st.write(f"O híbrido passa a compensar com **{r['equilibrio_b2b']:.0%}** "
             "das vendas para clientes do regime regular.")

mensal = (itens[itens.tipo == "venda"]
          .groupby("competencia")[["ibscbs_simples", "ibscbs_regular"]].sum()
          .rename(columns={"ibscbs_simples": "Simples integral",
                           "ibscbs_regular": "Débito no híbrido"}))
st.plotly_chart(px.bar(mensal, barmode="group", labels={"value": "R$"}),
                use_container_width=True)

with st.expander("Versão da base oficial usada"):
    st.json({"regime_regular": regular.versao(), "simples": simples.versao()})
```

Na versão 0.2, divida o `app.py` nas três páginas de `pages/` e adicione `exportar.py`. Escreva os testes de `comparar()` com um DataFrame pequeno de valores conhecidos: ele não depende da API, então roda no GitHub Actions.

## Passo a passo 4: deploy

O deploy é feito em duas fases. Na fase A, o app sobe no Streamlit Community Cloud em modo demo, de graça, e já serve de portfólio. Na fase B, a API sobe numa VPS e o app passa a calcular dados reais.

### Fase A: app no Streamlit Community Cloud (modo demo)

1. Confirme que estão no GitHub: `requirements.txt`, `data/exemplo_empresa.csv`, `data/cache_api/*.json` e `.streamlit/config.toml`. O arquivo `secrets.toml` **não** deve estar lá.
2. Acesse share.streamlit.io, entre com a conta do GitHub e clique em **Create app** → **Deploy a public app from GitHub**.
3. Preencha: repositório `pauloavm/simulador-rtc-simples`, branch `main`, arquivo principal `app.py`. Em **Advanced settings**, escolha Python 3.12.
4. Em **Secrets**, cole o equivalente ao `secrets.toml` com `MODO_DEMO = true`.
5. Escolha um subdomínio fácil, como `simulador-rtc.streamlit.app`, e clique em **Deploy**.
6. Teste no celular e no navegador anônimo. Cada `git push` na `main` republica o app automaticamente.

Limites do plano gratuito: os apps hibernam depois de 12 horas sem visitas e acordam quando alguém acessa; cada app tem cerca de 1 GB de memória. Para um simulador com CSVs pequenos, isso basta.

### Fase B: API numa VPS (modo real)

A API não pode rodar no Streamlit Cloud, que só executa Python. As duas calculadoras Java com `-Xmx512m` cabem numa VPS Linux de 2 GB de RAM (Hostinger, Contabo, Oracle Cloud ou similar).

1. Crie a VPS com Ubuntu LTS e instale o Docker: `curl -fsSL https://get.docker.com | sh`.
2. Aponte um registro DNS do tipo A (`api.seudominio.com.br`) para o IP da VPS.
3. Na VPS, clone o repositório, entre em `infra/` e crie um `.env` com `API_KEY=<chave longa e aleatória>`.
4. Suba tudo: `docker compose up -d --build`. O primeiro build demora alguns minutos.
5. Teste de fora: `curl -H "X-API-Key: <chave>" https://api.seudominio.com.br/simples/api/versao`. Sem o cabeçalho, a resposta deve ser 401.
6. No Streamlit Cloud, em **Settings → Secrets**, troque para:

```toml
MODO_DEMO = false
URL_REGIME_REGULAR = "https://api.seudominio.com.br/regular/api"
URL_SIMPLES = "https://api.seudominio.com.br/simples/api"
API_KEY = "<a mesma chave>"
```

7. **Atualização das tabelas oficiais:** um cron semanal na VPS rebuilda as imagens com a versão nova (`docker compose build --pull --no-cache && docker compose up -d`). Exiba na tela a versão retornada por `/versao`.

Recomendação: deixe o app público em modo demo e use o modo real num segundo app, privado (o plano gratuito permite um), ou só para clientes da licença comercial. Assim o custo da VPS não cresce com visitantes curiosos.

## Licenciamento duplo: grátis para uso não comercial, pago para uso comercial

Use a **PolyForm Noncommercial 1.0.0** no repositório e venda uma **licença comercial** separada. Esse modelo faz exatamente o que você pediu: código aberto para estudo, uso pessoal, acadêmico e por entidades sem fins lucrativos, e cobrança de quem usa para ganhar dinheiro (escritórios contábeis, consultorias, softwares que embutem o simulador).

Um cuidado de nomenclatura: uma licença que proíbe uso comercial **não** é "open source" pela definição da OSI. No README, descreva o projeto como **"código aberto para uso não comercial"** ou **"source-available"**, nunca só como "open source". Quem entende do assunto repara nisso.

| Modelo | Uso não comercial | Uso comercial | Ponto fraco |
| --- | --- | --- | --- |
| **PolyForm Noncommercial + licença comercial** (recomendado) | Livre | Só com licença paga | Não é OSI; algumas empresas evitam |
| AGPL-3.0 + licença comercial | Livre | Livre, mas quem oferece como serviço precisa abrir o código; quem não quer abrir compra a licença | Uso comercial que aceita abrir o código não paga nada |
| Business Source License (BSL 1.1) | Livre, com limite definido por você | Pago até a data de conversão; depois vira open source | Mais complexa de redigir |

### Arquivos a criar no repositório

1. **`LICENSE`:** o texto integral da PolyForm Noncommercial 1.0.0 (disponível em polyformproject.org), com a linha `Required Notice: Copyright (c) 2026 Paulo <sobrenome> (https://github.com/pauloavm)`.
2. **`COMMERCIAL-LICENSE.md`:** quem precisa de licença (exemplos concretos), o que ela inclui (uso comercial, suporte por e-mail, atualizações, acesso à API hospedada), faixas de preço e o contato. Exemplo de faixas:

   | Plano | Para quem | Inclui |
   | --- | --- | --- |
   | Profissional | Contador autônomo, até 30 CNPJs | Uso comercial + API hospedada |
   | Escritório | Escritórios contábeis | Usuários ilimitados + relatório com a marca do escritório |
   | OEM | Softwares que embutem o motor | Redistribuição + suporte prioritário |
3. **`NOTICE`:** crédito às calculadoras da Receita Federal (licença MIT), com links para os repositórios e cópia do aviso MIT. Seu repositório não copia o código deles (o Dockerfile clona no build), mas qualquer imagem Docker entregue a um cliente comercial leva o código MIT dentro, e o aviso precisa ir junto.
4. **`CLA.md` + CLA Assistant no GitHub:** todo contribuidor externo assina um acordo que permite a você relicenciar a contribuição. Sem isso, você não pode vender licença comercial de código escrito por terceiros.
5. **Cabeçalho nos arquivos `.py`:** `# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0`.
6. **Rodapé do app:** "Uso não comercial gratuito · Uso comercial requer licença", com link para `COMMERCIAL-LICENSE.md`.

### Como vender e receber

- **Cobrança:** link de pagamento no Mercado Pago, Hotmart ou Lemon Squeezy (aceita cartão internacional), com contrato de licença em PDF assinado digitalmente.
- **Nota fiscal:** emita pela sua empresa. Pergunte ao seu contador qual CNAE e regime cabem ao licenciamento de software.
- **Controle de acesso** da API hospedada: uma chave `X-API-Key` por cliente no Caddy (um bloco `@cliente` por chave) já resolve no começo.

### Riscos a evitar

- Não use o brasão, a marca ou o nome "Receita Federal" de forma que sugira um produto oficial. Use "baseado nas calculadoras oficiais publicadas pela Receita Federal".
- Inclua nos termos de uso que os resultados não são aconselhamento fiscal e limitam a responsabilidade ao valor pago.
- Isto não é orientação jurídica: antes da primeira venda, peça a um advogado para revisar `COMMERCIAL-LICENSE.md` e os termos de uso.

## Como usar como portfólio de dados

O projeto mostra a um recrutador as cinco coisas que uma vaga pleno de dados/BI pede: modelagem de um problema de negócio, pipeline em camadas, integração com API, visualização para decisão e entrega em produção. O README precisa deixar isso evidente em 30 segundos.

### Estrutura do README

1. **Uma frase** sobre o que o app resolve, mais o link do app no ar e um GIF de 15 segundos (upload do CSV → KPIs → controle θ).
2. **Selos:** CI passando, licença, versão do Python, link do Streamlit.
3. **O problema de negócio** em quatro linhas: a opção semestral pelo regime híbrido e o que está em jogo.
4. **Diagrama da arquitetura** (o da seção Arquitetura deste documento, exportado como PNG).
5. **Decisões técnicas e por quê:** comparação apenas do que muda entre cenários; modo demo com cache; motor oficial em vez de alíquotas fixas; camadas bronze/silver/gold.
6. **Como rodar localmente** em até cinco comandos.
7. **Limitações conhecidas** (isso passa maturidade).
8. **Licença:** uso não comercial gratuito e link para a licença comercial.

### O que enfatizar para recrutadores

| Competência que a vaga pede | Onde aparece no projeto |
| --- | --- |
| Modelagem de dados e regra de negócio | Layout do CSV, `cenarios.py`, fórmulas de vantagem e equilíbrio |
| Pipelines e ETL | `ingest.py` com validação pydantic, camadas bronze/silver/gold em DuckDB |
| Integração com APIs | `client.py` com retry, cache e versionamento da base |
| Visualização e storytelling | KPIs, curva de equilíbrio B2B, sensibilidade a θ |
| Engenharia e boas práticas | Testes, CI, Docker, segredos fora do Git |
| Conhecimento do negócio | Reforma tributária aplicada a uma decisão real das PMEs |

### Divulgação

- **Post no LinkedIn** em formato de estudo de caso: a dúvida das PMEs, um print do resultado com dados fictícios e o que você aprendeu com a calculadora oficial. Marque o tema (#ReformaTributaria #IBS #CBS #Streamlit) e não marque a Receita como se fosse parceira.
- **Fixe o repositório** no seu perfil do GitHub e coloque o link do app na seção Projetos do LinkedIn e do currículo.
- **Conecte com o app que você já publicou** ("quem sou eu em dados"): uma seção de projetos com link para o simulador.
- **Versão Power BI opcional:** exporte a camada gold para CSV e monte um painel com a mesma comparação. Isso mostra que você entrega a análise nas duas ferramentas mais pedidas nas vagas.

## Roadmap, riscos e checklist

### Roadmap por versão

1. **v0.1, portfólio:** app de uma página, modo demo, deploy no Streamlit Cloud, README e licença.
2. **v0.2, modo real:** API na VPS, três páginas, exportação Excel/PDF, testes e CI.
3. **v0.3, produto:** leitura de XML de NF-e e NFS-e (camada bronze), validação de cClassTrib contra `/dados-abertos`, relatório com a marca do escritório.
4. **v1.0, comercial:** multiempresa para escritórios (uma simulação por CNPJ), login, chave de API por cliente e histórico semestral.

### Riscos

| Risco | Impacto | Mitigação |
| --- | --- | --- |
| Mudança no esquema da API oficial | Quebra o `client.py` | Fixar `REPO_REF` numa versão; testes de contrato com respostas salvas |
| Build do Flyway falha numa versão nova | API não sobe | Manter a imagem anterior; rebuild semanal com alerta por e-mail |
| Calculadoras ainda em fase piloto | Resultado pode mudar | Mostrar a versão da base e o aviso legal em toda simulação |
| Simplificação do modelo (só IBS/CBS, premissa θ) | Decisão errada se o usuário tomar como definitiva | Mostrar a premissa ao lado do resultado e explicar a metodologia na página 3 |
| Endpoint `/versao` ausente no repositório do regime regular | Erro na tela de versão | Envolver `versao()` em `try/except` e cair para "versão não informada" |
| Dados de clientes reais no app público | Exposição de dados fiscais | Nada é gravado em disco; modo real só no app privado ou para licenciados |

### Checklist para o lançamento da v0.1

- [ ] Repositório público criado com a estrutura de pastas
- [ ] `exemplo_empresa.csv` fictício com 6 meses e os três tipos de cliente
- [ ] Calculadoras rodando em Docker local; esquema dos payloads conferido no Swagger
- [ ] Cache do modo demo gerado e versionado
- [ ] `LICENSE` (PolyForm NC), `COMMERCIAL-LICENSE.md`, `NOTICE` e `CLA.md` no repositório
- [ ] Aviso legal e versão da base visíveis no app
- [ ] Testes de `comparar()` passando no GitHub Actions
- [ ] App publicado no Streamlit Community Cloud e testado no celular
- [ ] README com GIF, diagrama e decisões técnicas
- [ ] Post de estudo de caso no LinkedIn e link no currículo

### Fontes

- [Calculadora RTC: regime regular (GitHub)](https://github.com/ReceitaFederal/calculadora-rtc-regime-regular)
- [Calculadora RTC: Simples Nacional (GitHub)](https://github.com/ReceitaFederal/calculadora-rtc-simples-nacional)
- [Gerador de DANFSe (GitHub)](https://github.com/ReceitaFederal/calculadora-rtc-gerador-danfse)
- [Opção do Simples pelo regime regular de IBS/CBS (Contábeis)](https://www.contabeis.com.br/artigos/77179/reforma-tributaria-simples-nacional-pode-optar-por-novos-tributos/)
- [Opção semestral e créditos para adquirentes (Sefin-RO)](https://reformatributaria.sefin.ro.gov.br/2025/08/26/simples-nacional-alteracoes-introduzidas-pela-reforma-tributaria/)
- [Limites do Streamlit Community Cloud (docs)](https://docs.streamlit.io/deploy/streamlit-community-cloud/manage-your-app)
