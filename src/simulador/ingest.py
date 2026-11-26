# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Bronze -> silver: lê o CSV do usuário, valida e normaliza cada coluna."""
from __future__ import annotations

import re

import pandas as pd

COLUNAS = [
    "competencia",     # AAAA-MM
    "tipo",            # venda | compra
    "ncm",             # 8 dígitos (MVP: mercadorias, NF-e)
    "cst",             # 3 dígitos do IBS/CBS (ex.: 000)
    "cclasstrib",      # 6 dígitos (ex.: 000001)
    "valor",           # base de cálculo em R$
    "uf",              # sigla
    "municipio_ibge",  # 7 dígitos
    "cliente_regime",  # regular | simples | pf (vazio nas compras)
]
TIPOS = {"venda", "compra"}
CLIENTES = {"regular", "simples", "pf"}


def _decimal(texto: str) -> float | None:
    s = str(texto).strip().replace("R$", "").replace(" ", "")
    if "," in s:  # formato brasileiro 1.234,56
        s = s.replace(".", "").replace(",", ".")
    try:
        return float(s)
    except ValueError:
        return None


def _digitos(texto: str) -> str:
    return re.sub(r"\D", "", str(texto))


def carregar_csv(origem) -> tuple[pd.DataFrame, list[str]]:
    """Retorna (linhas válidas, mensagens de erro). Aceita separador ',' ou ';'."""
    bruto = pd.read_csv(origem, dtype=str, sep=None, engine="python", encoding="utf-8-sig")
    bruto.columns = [c.strip().lower() for c in bruto.columns]
    faltando = [c for c in COLUNAS if c not in bruto.columns]
    if faltando:
        return pd.DataFrame(columns=COLUNAS + ["linha"]), [f"Colunas ausentes no CSV: {', '.join(faltando)}"]

    df = bruto[COLUNAS].fillna("").apply(lambda col: col.str.strip())
    df.insert(0, "linha", range(2, len(df) + 2))  # linha 1 = cabeçalho
    erros: list[str] = []
    validas = []

    for reg in df.to_dict("records"):
        problemas = []
        if not re.fullmatch(r"\d{4}-\d{2}", reg["competencia"]) or not 1 <= int(reg["competencia"][5:]) <= 12:
            problemas.append("competencia deve ser AAAA-MM")
        reg["tipo"] = reg["tipo"].lower()
        if reg["tipo"] not in TIPOS:
            problemas.append("tipo deve ser venda ou compra")
        reg["ncm"] = _digitos(reg["ncm"])
        if len(reg["ncm"]) != 8:
            problemas.append("ncm deve ter 8 dígitos")
        reg["cst"] = _digitos(reg["cst"]).zfill(3)
        reg["cclasstrib"] = _digitos(reg["cclasstrib"]).zfill(6)
        valor = _decimal(reg["valor"])
        if valor is None or valor <= 0:
            problemas.append("valor deve ser um número positivo")
        reg["valor"] = valor
        reg["uf"] = reg["uf"].upper()
        if not re.fullmatch(r"[A-Z]{2}", reg["uf"]):
            problemas.append("uf deve ter 2 letras")
        reg["municipio_ibge"] = _digitos(reg["municipio_ibge"])
        if len(reg["municipio_ibge"]) != 7:
            problemas.append("municipio_ibge deve ter 7 dígitos")
        reg["cliente_regime"] = reg["cliente_regime"].lower()
        if reg["tipo"] == "venda" and reg["cliente_regime"] not in CLIENTES:
            problemas.append("cliente_regime deve ser regular, simples ou pf nas vendas")

        if problemas:
            erros.append(f"Linha {reg['linha']}: " + "; ".join(problemas))
        else:
            validas.append(reg)

    return pd.DataFrame(validas, columns=["linha"] + COLUNAS), erros
