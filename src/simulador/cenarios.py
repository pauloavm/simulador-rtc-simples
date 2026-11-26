# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Silver -> gold: IBS/CBS por linha nos dois cenários e comparação entre eles.

Cenário A (Simples integral): IBS/CBS dentro do DAS; sem crédito sobre compras;
    o cliente do regime regular se credita só do valor recolhido no DAS.
Cenário B (híbrido): IBS/CBS pelo regime regular; débito nas vendas, crédito nas compras;
    o cliente do regime regular se credita do valor destacado.
Os demais tributos do DAS são iguais nos dois cenários e não entram na comparação.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np
import pandas as pd

from .client import (
    EP_REGULAR,
    EP_SIMPLES,
    AliquotasNominais,
    AliquotasSimples,
    Calculadora,
    payload_regular,
    payload_simples,
    valor_regular,
    valor_simples,
)


@dataclass(frozen=True)
class Parametros:
    aliq_regular: AliquotasNominais
    aliq_simples: AliquotasSimples


# ---------- Motor ilustrativo (modo demonstração, sem API) ----------
def _local_regular(linha: dict, p: Parametros) -> float:
    a = p.aliq_regular
    return round(float(linha["valor"]) * (a.cbs + a.ibs_uf + a.ibs_mun) / 100, 2)


def _local_simples(linha: dict, p: Parametros) -> float:
    a = p.aliq_simples
    return round(float(linha["valor"]) * (a.pcbs + a.pibs) / 100, 2)


def calcular_itens(df: pd.DataFrame, p: Parametros, regular: Calculadora | None = None,
                   simples: Calculadora | None = None) -> tuple[pd.DataFrame, list[str]]:
    """Sem clientes HTTP = modo demonstração (cálculo local, sem reduções por cClassTrib)."""
    demo = regular is None or simples is None
    reg_vals, sn_vals, erros = [], [], []
    for linha in df.to_dict("records"):
        try:
            if demo:
                v_reg = _local_regular(linha, p)
                v_sn = _local_simples(linha, p) if linha["tipo"] == "venda" else 0.0
            else:
                v_reg = valor_regular(regular.post(EP_REGULAR, payload_regular(linha, p.aliq_regular)))
                v_sn = (valor_simples(simples.post(EP_SIMPLES, payload_simples(linha, p.aliq_simples)))
                        if linha["tipo"] == "venda" else 0.0)
        except Exception as exc:  # noqa: BLE001 - qualquer falha vira aviso da linha
            erros.append(f"Linha {linha['linha']}: {exc}")
            v_reg, v_sn = np.nan, np.nan
        reg_vals.append(v_reg)
        sn_vals.append(v_sn)
    out = df.copy()
    out["ibscbs_regular"] = reg_vals
    out["ibscbs_simples"] = sn_vals
    return out, erros


def comparar(itens: pd.DataFrame, theta: float) -> dict:
    ok = itens.dropna(subset=["ibscbs_regular", "ibscbs_simples"])
    vendas = ok[ok.tipo == "venda"]
    compras = ok[ok.tipo == "compra"]
    b2b = vendas[vendas.cliente_regime == "regular"]

    imposto_a = float(vendas.ibscbs_simples.sum())
    credito_cli_a = float(b2b.ibscbs_simples.sum())

    saldo_b = float(vendas.ibscbs_regular.sum() - compras.ibscbs_regular.sum())
    imposto_b = max(0.0, saldo_b)
    credito_cli_b = float(b2b.ibscbs_regular.sum())

    delta_imposto = imposto_a - imposto_b
    delta_credito = credito_cli_b - credito_cli_a
    receita = float(vendas.valor.sum())
    receita_b2b = float(b2b.valor.sum())
    credito_por_real_b2b = delta_credito / receita_b2b if receita_b2b else 0.0

    denom = theta * receita * credito_por_real_b2b
    equilibrio = (-delta_imposto / denom) if denom else None

    return {
        "receita": receita,
        "share_b2b": receita_b2b / receita if receita else 0.0,
        "imposto_a": imposto_a,
        "imposto_b": imposto_b,
        "credito_acumulado_b": max(0.0, -saldo_b),
        "credito_cliente_a": credito_cli_a,
        "credito_cliente_b": credito_cli_b,
        "vantagem_b": delta_imposto + theta * delta_credito,
        "carga_a": imposto_a / receita if receita else 0.0,
        "carga_b": imposto_b / receita if receita else 0.0,
        "equilibrio_b2b": equilibrio if equilibrio is not None and 0 <= equilibrio <= 1 else None,
        "delta_imposto": delta_imposto,
        "credito_por_real_b2b": credito_por_real_b2b,
    }


def curva_equilibrio(r: dict, theta: float, passos: int = 21) -> pd.DataFrame:
    """Vantagem do híbrido para cada % de vendas a clientes do regime regular (mesma receita)."""
    shares = np.linspace(0, 1, passos)
    vant = r["delta_imposto"] + theta * shares * r["receita"] * r["credito_por_real_b2b"]
    return pd.DataFrame({"% vendas B2B (regime regular)": shares * 100, "Vantagem do híbrido (R$)": vant})
