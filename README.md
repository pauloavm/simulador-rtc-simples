# Simulador RTC: Simples integral ou regime híbrido de IBS/CBS?

[![CI](https://github.com/pauloavm/simulador-rtc-simples/actions/workflows/ci.yml/badge.svg)](https://github.com/pauloavm/simulador-rtc-simples/actions)
![Python](https://img.shields.io/badge/python-3.12-blue)
![Licença](https://img.shields.io/badge/licen%C3%A7a-PolyForm%20Noncommercial-orange)

App Streamlit que ajuda empresas do Simples Nacional e seus contadores a decidir, a cada semestre a partir de 2027,
entre manter o IBS e a CBS no DAS ou apurá-los pelo regime regular (LC 214/2025, art. 41).
O cálculo usa as calculadoras oficiais publicadas pela Receita Federal no GitHub.

**App no ar:** https://simulador-rtc.streamlit.app <!-- ajuste após o deploy -->

> Ferramenta de apoio à decisão. Não substitui análise contábil ou jurídica. Projeto independente,
> sem vínculo com a Receita Federal.

## O problema

Dentro do Simples, o cliente PJ do regime regular só se credita do IBS/CBS recolhido no DAS. No regime híbrido,
o cliente se credita do valor destacado na nota, e a empresa passa a tomar crédito sobre as próprias compras.
Em troca, a empresa paga mais IBS/CBS. A resposta depende do mix de clientes e da estrutura de custos.

## O que o app entrega

- IBS/CBS a pagar nos dois cenários e carga sobre a receita.
- Crédito adicional entregue a clientes B2B.
- **Ponto de equilíbrio:** o percentual de vendas para clientes do regime regular a partir do qual o híbrido compensa.
- Sensibilidade à premissa comercial θ (quanto do ganho do cliente vira preço).
- Exportação em Excel com resumo, itens e premissas.

## Arquitetura

```
Navegador → Streamlit Community Cloud (app.py, src/simulador)
                 │  HTTPS + X-API-Key
                 ▼
           VM Oracle Always Free: Caddy → calculadora regime regular (:8080)
                                        → calculadora Simples Nacional (:8082)
```

| Camada | Arquivo | Papel |
| --- | --- | --- |
| Bronze → silver | `src/simulador/ingest.py` | Lê e valida o CSV (aceita `;`, `,` e formato 1.234,56) |
| Integração | `src/simulador/client.py` | Payloads conforme o código-fonte oficial, retry, leitura do `estadoItem` |
| Silver → gold | `src/simulador/cenarios.py` | Cenários A e B, vantagem, ponto de equilíbrio |
| Apresentação | `app.py` | KPIs, gráficos, exportação |
| Infra | `infra/` | Docker (x86 e ARM), Caddy com HTTPS, scripts para a Oracle |

**Decisões técnicas**
- Compara só o que muda entre os cenários (IBS/CBS); os demais tributos do DAS saem da conta.
- **Modo demonstração** com cálculo local ilustrativo: o portfólio funciona mesmo sem a API no ar.
- Alíquotas entram como parâmetro: desde 2027 a calculadora exige `aliquotasNominais` na requisição.
- A API fica atrás de uma chave; o app público não expõe a VM.

## Rodar localmente (Windows)

Crie o ambiente virtual **fora do OneDrive** para a sincronização não travar milhares de arquivos:

```powershell
cd "C:\Users\paulo\OneDrive\Works\Produtos_Munhoz\Digitais\simulador-rtc-simples"
py -3.12 -m venv $HOME\.venvs\simulador-rtc
& $HOME\.venvs\simulador-rtc\Scripts\Activate.ps1
pip install -r requirements-dev.txt
pytest -q
streamlit run app.py
```

Sem `.streamlit/secrets.toml`, o app abre em modo demonstração com `data/exemplo_empresa.csv` (dados fictícios).

## Layout do CSV

| Coluna | Exemplo | Observação |
| --- | --- | --- |
| `competencia` | 2027-07 | AAAA-MM |
| `tipo` | venda | `venda` ou `compra` |
| `ncm` | 61091000 | 8 dígitos (v0.1: só mercadorias) |
| `cst` | 000 | CST do IBS/CBS |
| `cclasstrib` | 000001 | Classificação tributária |
| `valor` | 18500.00 | Base de cálculo em R$ |
| `uf` | SP | |
| `municipio_ibge` | 3547809 | Código IBGE (7 dígitos) |
| `cliente_regime` | regular | `regular`, `simples` ou `pf`; vazio nas compras |

## Deploy gratuito

1. **App:** share.streamlit.io → *Create app* → este repositório, `app.py`, Python 3.12.
2. **API (opcional):** siga [`docs/DEPLOY-ORACLE.md`](docs/DEPLOY-ORACLE.md) (Oracle Always Free + DuckDNS + Caddy).

## Limitações conhecidas (v0.1)

- Somente NF-e/mercadorias; NFS-e e serviços ficam para a v0.2.
- O modo demonstração ignora reduções por cClassTrib.
- A integração com a API segue o código-fonte publicado, mas ainda não foi testada contra a API no ar.
- Ressarcimento, Imposto Seletivo e compras governamentais não são tratados.
- As calculadoras oficiais estão em fase piloto.

## Licença

**Código aberto para uso não comercial** sob a [PolyForm Noncommercial 1.0.0](LICENSE): estudo, uso pessoal,
pesquisa, ensino e entidades sem fins lucrativos.

**Uso comercial requer licença paga**: escritórios contábeis, consultorias e softwares que embutem o simulador.
Veja [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md).

As calculadoras da Receita Federal são distribuídas sob a licença MIT (veja [NOTICE](NOTICE)).
Contribuições exigem aceite do [CLA](CLA.md).
