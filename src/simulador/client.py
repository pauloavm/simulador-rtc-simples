# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Cliente HTTP das calculadoras oficiais da Receita Federal.

Contratos conferidos no código-fonte público (nov/2026):
- Regime regular: POST /calculadora/observabilidade/regime-geral (docs/exemplos.md do repo).
  A partir de 2027, `aliquotasNominais` é obrigatório; em 2026, é proibido.
- Simples Nacional: POST /calculadora/observabilidade/simples-nacional
  (OperacaoSimplesInput: data, tpDoc, CRT, itens com cAtivSN, pCBSSN, pIBSSN).
A integração ainda não foi testada contra a API no ar: confira no Swagger antes do uso real.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

import httpx
from tenacity import retry, retry_if_exception, stop_after_attempt, wait_exponential

EP_REGULAR = "/calculadora/observabilidade/regime-geral"
EP_SIMPLES = "/calculadora/observabilidade/simples-nacional"
ESTADOS_OK = {"CALCULADO", "CALCULO_SIMULADO"}


@dataclass(frozen=True)
class AliquotasNominais:
    """Alíquotas nominais do regime regular, em pontos percentuais (obrigatórias a partir de 2027)."""
    cbs: float
    ibs_uf: float
    ibs_mun: float


@dataclass(frozen=True)
class AliquotasSimples:
    """Alíquotas efetivas de CBS/IBS no Simples (PGDAS), em pontos percentuais."""
    pcbs: float
    pibs: float
    c_ativ_sn: str = "01"


class ErroCalculadora(Exception):
    """A API respondeu, mas o item não foi calculado."""


def _reexecutar(exc: BaseException) -> bool:
    if isinstance(exc, httpx.TransportError):
        return True  # rede ou API "acordando"
    return isinstance(exc, httpx.HTTPStatusError) and exc.response.status_code >= 500


class Calculadora:
    def __init__(self, base_url: str, api_key: str = "", timeout: float = 60):
        self.base_url = base_url.rstrip("/")
        self.headers = {"X-API-Key": api_key} if api_key else {}
        self.timeout = timeout

    @retry(retry=retry_if_exception(_reexecutar), stop=stop_after_attempt(4),
           wait=wait_exponential(min=2, max=20), reraise=True)
    def post(self, endpoint: str, payload: dict) -> dict[str, Any]:
        r = httpx.post(self.base_url + endpoint, json=payload, headers=self.headers, timeout=self.timeout)
        if r.status_code == 422:
            raise ErroCalculadora(f"HTTP 422: {r.text[:300]}")
        r.raise_for_status()
        return r.json()

    def versao(self) -> dict[str, Any]:
        try:
            r = httpx.get(self.base_url + "/versao", headers=self.headers, timeout=15)
            r.raise_for_status()
            return r.json()
        except Exception as exc:  # noqa: BLE001 - o repo do regime regular pode não expor /versao
            return {"versao": "não informada", "detalhe": str(exc)[:120]}


# ---------- Regime regular ----------
def payload_regular(linha: dict, aliq: AliquotasNominais) -> dict:
    item: dict[str, Any] = {
        "numero": 1,
        "ncm": linha["ncm"],
        "cst": linha["cst"],
        "cClassTrib": linha["cclasstrib"],
        "baseCalculo": round(float(linha["valor"]), 2),
    }
    if int(linha["competencia"][:4]) >= 2027:
        item["aliquotasNominais"] = {"cbs": aliq.cbs, "ibsEstadual": aliq.ibs_uf, "ibsMunicipal": aliq.ibs_mun}
    return {
        "id": f"rr-{linha['linha']}",
        "versao": "1.0.0",
        "dhFatoGerador": f"{linha['competencia']}-15T12:00:00-03:00",
        "municipio": int(linha["municipio_ibge"]),
        "uf": linha["uf"],
        "itens": [item],
    }


def _erros_itens(resp: dict) -> list[str]:
    msgs = []
    for obj in resp.get("objetos", []):
        if obj.get("estadoItem") not in ESTADOS_OK:
            detalhes = obj.get("erros") or [{"detail": obj.get("motivoEstado") or obj.get("estadoItem")}]
            msgs += [f"{e.get('code', '')} {e.get('detail', '')}".strip() for e in detalhes]
    return msgs


def valor_regular(resp: dict) -> float:
    """IBS (UF + município) + CBS do item, lidos do total da operação."""
    erros = _erros_itens(resp)
    if erros:
        raise ErroCalculadora("; ".join(erros))
    tot = resp["total"]["tribCalc"]["IBSCBSTot"]
    return float(tot["gIBS"]["vIBS"]) + float(tot["gCBS"]["vCBS"])


# ---------- Simples Nacional ----------
def payload_simples(linha: dict, aliq: AliquotasSimples) -> dict:
    return {
        "id": f"sn-{linha['linha']}",
        "versao": "2.0.0",
        "data": f"{linha['competencia']}-15",
        "tpDoc": "55",  # NF-e
        "CRT": "1",     # Simples Nacional
        "itens": [{
            "numero": 1,
            "cAtivSN": aliq.c_ativ_sn,
            "cClassTrib": linha["cclasstrib"],
            "ncm": linha["ncm"],
            "baseCalculo": f"{float(linha['valor']):.2f}",
            "valorImpostoSeletivo": "0.00",
            "pCBSSN": f"{aliq.pcbs}",
            "pIBSSN": f"{aliq.pibs}",
        }],
    }


def valor_simples(resp: dict) -> float:
    """vIBSSN + vCBSSN da operação (parcela de IBS/CBS recolhida no DAS)."""
    erros = _erros_itens(resp)
    if erros:
        raise ErroCalculadora("; ".join(erros))
    tot = resp.get("total") or {}
    return float(tot.get("vIBSSNtot") or 0) + float(tot.get("vCBSSNtot") or 0)
