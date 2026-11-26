import pandas as pd
import pytest

from src.simulador.cenarios import Parametros, calcular_itens, comparar, curva_equilibrio
from src.simulador.client import AliquotasNominais, AliquotasSimples

P = Parametros(AliquotasNominais(10.0, 0.0, 0.0), AliquotasSimples(2.0, 0.0))


def _df():
    return pd.DataFrame([
        {"linha": 2, "competencia": "2027-07", "tipo": "venda", "ncm": "61091000", "cst": "000",
         "cclasstrib": "000001", "valor": 1000.0, "uf": "SP", "municipio_ibge": "3547809",
         "cliente_regime": "regular"},
        {"linha": 3, "competencia": "2027-07", "tipo": "venda", "ncm": "61091000", "cst": "000",
         "cclasstrib": "000001", "valor": 1000.0, "uf": "SP", "municipio_ibge": "3547809",
         "cliente_regime": "pf"},
        {"linha": 4, "competencia": "2027-07", "tipo": "compra", "ncm": "61091000", "cst": "000",
         "cclasstrib": "000001", "valor": 800.0, "uf": "SP", "municipio_ibge": "3547809",
         "cliente_regime": ""},
    ])


def test_calculo_local_demo():
    itens, erros = calcular_itens(_df(), P)
    assert erros == []
    assert itens.ibscbs_regular.tolist() == [100.0, 100.0, 80.0]
    assert itens.ibscbs_simples.tolist() == [20.0, 20.0, 0.0]  # compra não gera IBS/CBS no DAS


def test_comparar_valores_conhecidos():
    itens, _ = calcular_itens(_df(), P)
    r = comparar(itens, theta=0.5)
    assert r["imposto_a"] == pytest.approx(40.0)
    assert r["imposto_b"] == pytest.approx(120.0)          # 200 de débito - 80 de crédito
    assert r["credito_cliente_a"] == pytest.approx(20.0)
    assert r["credito_cliente_b"] == pytest.approx(100.0)
    assert r["vantagem_b"] == pytest.approx(-80 + 0.5 * 80)  # -40
    assert r["share_b2b"] == pytest.approx(0.5)
    # equilíbrio: -80 + 0,5 * s * 2000 * 0,08 = 0  ->  s = 1,0
    assert r["equilibrio_b2b"] == pytest.approx(1.0)


def test_curva_cruza_zero_no_equilibrio():
    itens, _ = calcular_itens(_df(), P)
    r = comparar(itens, theta=0.5)
    curva = curva_equilibrio(r, 0.5)
    assert curva.iloc[-1, 1] == pytest.approx(0.0)
    assert curva.iloc[0, 1] == pytest.approx(-80.0)


def test_sem_vendas_b2b_nao_quebra():
    df = _df()
    df.loc[0, "cliente_regime"] = "pf"
    itens, _ = calcular_itens(df, P)
    r = comparar(itens, theta=0.5)
    assert r["equilibrio_b2b"] is None
