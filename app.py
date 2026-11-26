# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Simulador RTC: Simples integral x regime híbrido de IBS/CBS."""
from __future__ import annotations

from pathlib import Path

import pandas as pd
import plotly.express as px
import streamlit as st

from src.simulador import __version__, config
from src.simulador.cenarios import Parametros, calcular_itens, comparar, curva_equilibrio
from src.simulador.client import AliquotasNominais, AliquotasSimples, Calculadora
from src.simulador.exportar import para_excel
from src.simulador.ingest import COLUNAS, carregar_csv

EXEMPLO = Path(__file__).parent / "data" / "exemplo_empresa.csv"


def brl(v: float) -> str:
    return f"R$ {v:,.2f}".replace(",", "X").replace(".", ",").replace("X", ".")


st.set_page_config(page_title="Simulador RTC · Simples x Híbrido", page_icon="⚖️", layout="wide")
st.title("Simples integral ou regime híbrido de IBS/CBS?")
st.caption(
    "Ferramenta de apoio à decisão: não substitui análise contábil ou jurídica. Projeto independente, "
    "baseado nas calculadoras oficiais publicadas pela Receita Federal (fase piloto)."
)

# ---------------- Barra lateral ----------------
with st.sidebar:
    st.header("1. Dados")
    arquivo = st.file_uploader("Vendas e compras (CSV)", type="csv",
                               help="Colunas: " + ", ".join(COLUNAS))
    st.download_button("Baixar CSV de exemplo", EXEMPLO.read_bytes(), "exemplo_empresa.csv", "text/csv")

    st.header("2. Regime regular (alíquotas nominais, %)")
    st.caption("Obrigatórias na calculadora a partir de 2027. Padrão = exemplo oficial da Receita; confirme o ano.")
    cbs = st.number_input("CBS", 0.0, 30.0, 8.8, 0.1)
    ibs_uf = st.number_input("IBS estadual", 0.0, 30.0, 0.05, 0.01, format="%.4f")
    ibs_mun = st.number_input("IBS municipal", 0.0, 30.0, 0.05, 0.01, format="%.4f")

    st.header("3. Simples (alíquotas efetivas, %)")
    st.caption("Parcela de CBS e IBS da sua alíquota efetiva no DAS (PGDAS). Padrão = exemplo do Anexo I.")
    pcbs = st.number_input("CBS no Simples", 0.0, 30.0, 1.1612, 0.01, format="%.4f")
    pibs = st.number_input("IBS no Simples", 0.0, 30.0, 0.0129, 0.001, format="%.4f")
    c_ativ = st.text_input("Código de atividade (cAtivSN)", "01", max_chars=2)

    st.header("4. Premissa comercial")
    theta = st.slider("Parcela do crédito extra do cliente que vira preço (θ)", 0.0, 1.0, 0.5, 0.05,
                      help="0 = o cliente fica com todo o ganho; 1 = você captura todo o ganho no preço.")

    if config.MODO_DEMO:
        st.info("Modo demonstração: cálculo ilustrativo local, sem reduções por cClassTrib. "
                "Os valores não são oficiais.")
    st.caption(f"v{__version__} · Uso não comercial gratuito · Uso comercial requer licença")

# ---------------- Dados ----------------
df, erros_csv = carregar_csv(arquivo if arquivo else EXEMPLO)
if erros_csv:
    with st.expander(f"{len(erros_csv)} linha(s) ignorada(s) no CSV", expanded=df.empty):
        st.write("\n".join(f"- {e}" for e in erros_csv))
if df.empty:
    st.stop()

params = Parametros(AliquotasNominais(cbs, ibs_uf, ibs_mun), AliquotasSimples(pcbs, pibs, c_ativ.zfill(2)))


@st.cache_data(show_spinner="Calculando IBS/CBS item a item...")
def processar(dados: pd.DataFrame, p: Parametros, demo: bool):
    if demo:
        return calcular_itens(dados, p)
    return calcular_itens(dados, p,
                          Calculadora(config.URL_REGULAR, config.API_KEY),
                          Calculadora(config.URL_SIMPLES, config.API_KEY))


itens, erros_api = processar(df, params, config.MODO_DEMO)
r = comparar(itens, theta)  # recalcula na hora ao mover θ, sem chamar a API de novo

# ---------------- Resultado ----------------
veredito = "o regime híbrido" if r["vantagem_b"] > 0 else "o Simples integral"
st.subheader(f"Com essas premissas, {veredito} é mais vantajoso: {brl(abs(r['vantagem_b']))} no período")

c1, c2, c3, c4 = st.columns(4)
c1.metric("IBS/CBS · Simples integral", brl(r["imposto_a"]), f"{r['carga_a']:.2%} da receita", delta_color="off")
c2.metric("IBS/CBS · Híbrido", brl(r["imposto_b"]), f"{r['carga_b']:.2%} da receita", delta_color="off")
c3.metric("Crédito extra a clientes B2B", brl(r["credito_cliente_b"] - r["credito_cliente_a"]))
c4.metric("Vendas a clientes do regime regular", f"{r['share_b2b']:.0%}")

if r["credito_acumulado_b"] > 0:
    st.warning(f"No híbrido, os créditos superam os débitos em {brl(r['credito_acumulado_b'])}. "
               "Pedir ressarcimento traz travas para voltar ao regime unificado (LC 214/2025).")

aba1, aba2, aba3 = st.tabs(["Ponto de equilíbrio", "Mês a mês", "Itens e erros"])

with aba1:
    curva = curva_equilibrio(r, theta)
    fig = px.line(curva, x="% vendas B2B (regime regular)", y="Vantagem do híbrido (R$)", markers=True)
    fig.add_hline(y=0, line_dash="dash")
    fig.add_vline(x=r["share_b2b"] * 100, line_dash="dot", annotation_text="mix atual")
    st.plotly_chart(fig, width="stretch")
    if r["equilibrio_b2b"] is not None:
        st.write(f"O híbrido passa a compensar a partir de **{r['equilibrio_b2b']:.0%}** das vendas "
                 "para clientes do regime regular, mantidas as demais premissas.")
    else:
        st.write("Não há ponto de equilíbrio entre 0% e 100% com essas premissas.")

with aba2:
    vendas = itens[itens.tipo == "venda"]
    compras = itens[itens.tipo == "compra"]
    mensal = pd.DataFrame({
        "Simples integral": vendas.groupby("competencia").ibscbs_simples.sum(),
        "Híbrido (débito - crédito)": vendas.groupby("competencia").ibscbs_regular.sum()
        .sub(compras.groupby("competencia").ibscbs_regular.sum(), fill_value=0),
    }).fillna(0)
    st.plotly_chart(px.bar(mensal, barmode="group", labels={"value": "IBS/CBS (R$)", "competencia": "Mês",
                                                            "variable": "Cenário"}),
                    width="stretch")

with aba3:
    st.dataframe(itens, width="stretch", hide_index=True)
    if erros_api:
        st.error(f"{len(erros_api)} item(ns) não calculado(s) pela API:")
        st.write("\n".join(f"- {e}" for e in erros_api))

premissas = {
    "Modo": "demonstração (ilustrativo)" if config.MODO_DEMO else "calculadoras oficiais",
    "CBS nominal (%)": cbs, "IBS estadual nominal (%)": ibs_uf, "IBS municipal nominal (%)": ibs_mun,
    "CBS no Simples (%)": pcbs, "IBS no Simples (%)": pibs, "cAtivSN": c_ativ, "θ": theta,
}
st.download_button("Baixar resultado em Excel", para_excel(r, itens, premissas), "simulacao_rtc.xlsx",
                   "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")

if not config.MODO_DEMO:
    with st.expander("Versão das bases oficiais"):
        st.json({"regime_regular": Calculadora(config.URL_REGULAR, config.API_KEY).versao(),
                 "simples": Calculadora(config.URL_SIMPLES, config.API_KEY).versao()})
