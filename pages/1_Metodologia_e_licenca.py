# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import streamlit as st

st.set_page_config(page_title="Metodologia e licença", page_icon="📘", layout="wide")
st.title("Metodologia e licença")

st.markdown(r"""
### O que o simulador compara
A LC 214/2025 permite à empresa do Simples Nacional apurar IBS e CBS pelo **regime regular**
(o "regime híbrido"), mantendo os demais tributos no DAS. A opção é semestral.

O simulador compara apenas o que muda entre as duas opções:

| | Simples integral (A) | Híbrido (B) |
|---|---|---|
| IBS/CBS a pagar | parcela do DAS | débito nas vendas − crédito nas compras |
| Crédito ao cliente do regime regular | limitado ao valor recolhido no DAS | IBS/CBS destacado na nota |

Os demais tributos do DAS são iguais nos dois cenários e ficam fora da conta.

### Fórmulas
- Vantagem do híbrido = (IBS/CBS em A − IBS/CBS em B) + θ × (crédito ao cliente em B − crédito em A)
- θ é a parcela do ganho de crédito do cliente que a empresa consegue capturar em preço (premissa sua).
- Ponto de equilíbrio = % de vendas a clientes do regime regular em que a vantagem é zero.

### Limitações da versão 0.1
- Somente mercadorias (NF-e, NCM). Serviços com NFS-e ficam para uma próxima versão.
- No modo demonstração o cálculo é local e ignora reduções por cClassTrib.
- Ressarcimento de créditos, Imposto Seletivo e compras governamentais não são tratados.
- As calculadoras oficiais estão em fase piloto; as tabelas mudam com frequência.

### Licença
Código aberto para **uso não comercial** sob a PolyForm Noncommercial 1.0.0.
**Uso comercial** (escritórios, consultorias, softwares que embutem o simulador) requer licença paga:
veja `COMMERCIAL-LICENSE.md` no repositório.

Projeto independente, sem vínculo com a Receita Federal. As calculadoras oficiais são distribuídas
pela Receita sob a licença MIT.
""")
