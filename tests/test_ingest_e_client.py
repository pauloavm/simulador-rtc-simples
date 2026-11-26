import io
from pathlib import Path

import pytest

from src.simulador.client import (
    AliquotasNominais,
    AliquotasSimples,
    ErroCalculadora,
    payload_regular,
    payload_simples,
    valor_regular,
    valor_simples,
)
from src.simulador.ingest import carregar_csv

CAB = "competencia;tipo;ncm;cst;cclasstrib;valor;uf;municipio_ibge;cliente_regime\n"


def test_csv_de_exemplo_e_valido():
    df, erros = carregar_csv(Path(__file__).parents[1] / "data" / "exemplo_empresa.csv")
    assert erros == []
    assert len(df) == 30


def test_ingest_formato_brasileiro_e_erros():
    csv = CAB + "2027-07;venda;6109.10.00;0;1;1.234,56;sp;3547809;regular\n" \
                "2027-13;venda;123;000;000001;-5;SP;1;fornecedor\n"
    df, erros = carregar_csv(io.StringIO(csv))
    assert len(df) == 1 and len(erros) == 1
    linha = df.iloc[0]
    assert linha.ncm == "61091000" and linha.cst == "000" and linha.cclasstrib == "000001"
    assert linha.valor == pytest.approx(1234.56) and linha.uf == "SP"
    assert "Linha 3" in erros[0]


LINHA = {"linha": 2, "competencia": "2027-07", "tipo": "venda", "ncm": "61091000", "cst": "000",
         "cclasstrib": "000001", "valor": 1000.0, "uf": "SP", "municipio_ibge": "3547809",
         "cliente_regime": "regular"}


def test_payload_regular_exige_aliquotas_so_a_partir_de_2027():
    a = AliquotasNominais(8.8, 0.05, 0.05)
    assert "aliquotasNominais" in payload_regular(LINHA, a)["itens"][0]
    assert "aliquotasNominais" not in payload_regular({**LINHA, "competencia": "2026-11"}, a)["itens"][0]
    p = payload_regular(LINHA, a)
    assert p["dhFatoGerador"].startswith("2027-07-15") and p["municipio"] == 3547809


def test_payload_simples():
    p = payload_simples(LINHA, AliquotasSimples(1.1612, 0.0129, "01"))
    item = p["itens"][0]
    assert p["data"] == "2027-07-15" and p["CRT"] == "1" and p["tpDoc"] == "55"
    assert item["baseCalculo"] == "1000.00" and item["pCBSSN"] == "1.1612"


def test_leitura_resposta_regular_e_erro():
    ok = {"objetos": [{"nObj": 1, "estadoItem": "CALCULO_SIMULADO"}],
          "total": {"tribCalc": {"IBSCBSTot": {"gIBS": {"vIBS": "1.00"}, "gCBS": {"vCBS": "88.00"}}}}}
    assert valor_regular(ok) == pytest.approx(89.0)
    erro = {"objetos": [{"nObj": 1, "estadoItem": "INCONSISTENCIA_ENTRADA",
                         "erros": [{"code": "REG-011", "detail": "NCM não vinculada"}]}]}
    with pytest.raises(ErroCalculadora, match="REG-011"):
        valor_regular(erro)


def test_leitura_resposta_simples():
    ok = {"objetos": [{"nObj": 1, "estadoItem": "CALCULADO"}],
          "total": {"vIBSSNtot": "0.13", "vCBSSNtot": "11.61"}}
    assert valor_simples(ok) == pytest.approx(11.74)
