# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Exporta o resultado para Excel (resumo + itens + premissas)."""
from __future__ import annotations

import io

import pandas as pd

ROTULOS = {
    "receita": "Receita de vendas (R$)",
    "share_b2b": "Vendas a clientes do regime regular (%)",
    "imposto_a": "IBS/CBS - Simples integral (R$)",
    "imposto_b": "IBS/CBS - Híbrido (R$)",
    "credito_acumulado_b": "Crédito acumulado no híbrido (R$)",
    "credito_cliente_a": "Crédito ao cliente - Simples integral (R$)",
    "credito_cliente_b": "Crédito ao cliente - Híbrido (R$)",
    "vantagem_b": "Vantagem do híbrido (R$)",
    "carga_a": "Carga IBS/CBS - Simples integral (%)",
    "carga_b": "Carga IBS/CBS - Híbrido (%)",
    "equilibrio_b2b": "Ponto de equilíbrio B2B (%)",
}


def para_excel(resultado: dict, itens: pd.DataFrame, premissas: dict) -> bytes:
    resumo = pd.DataFrame(
        [(rotulo, resultado.get(chave)) for chave, rotulo in ROTULOS.items()],
        columns=["Indicador", "Valor"],
    )
    buf = io.BytesIO()
    with pd.ExcelWriter(buf, engine="openpyxl") as xls:
        resumo.to_excel(xls, sheet_name="Resumo", index=False)
        itens.to_excel(xls, sheet_name="Itens", index=False)
        pd.DataFrame(list(premissas.items()), columns=["Premissa", "Valor"]).to_excel(
            xls, sheet_name="Premissas", index=False)
    return buf.getvalue()
