# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Configuração lida de st.secrets (local: .streamlit/secrets.toml; nuvem: painel Secrets)
ou de variáveis de ambiente, nessa ordem."""
from __future__ import annotations

import os


def _segredo(nome: str, padrao: str) -> str:
    try:
        import streamlit as st

        return str(st.secrets.get(nome, os.getenv(nome, padrao)))
    except Exception:  # noqa: BLE001 - sem secrets.toml ou fora do Streamlit (testes)
        return os.getenv(nome, padrao)


def _bool(valor: str) -> bool:
    return str(valor).strip().lower() in {"1", "true", "sim", "yes"}


MODO_DEMO: bool = _bool(_segredo("MODO_DEMO", "true"))
URL_REGULAR: str = _segredo("URL_REGIME_REGULAR", "http://localhost:8080/api")
URL_SIMPLES: str = _segredo("URL_SIMPLES", "http://localhost:8082/api")
API_KEY: str = _segredo("API_KEY", "")
