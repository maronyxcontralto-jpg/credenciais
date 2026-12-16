# Testes

## Já executados durante o desenvolvimento

Executados numa base de dados PostgreSQL 16 com a mesma estrutura do Supabase (`tests/sql/`), num browser real (Chrome) com os ecrãs da aplicação, e com o ficheiro Excel real (apenas leitura local, para validar a leitura; os testes funcionais usaram o ficheiro anonimizado).

| # | Teste | Resultado |
|---|---|---|
| 3 | Importação inicial | ✅ 567 inscrições · 1.187 adultos · 270 menores · 1.457 participantes · 399 grupos · maior grupo 29 · 38 emails repetidos — iguais aos valores indicados |
| 3 | Pré-visualização não grava nada | ✅ |
| 4–7 | Pesquisa por nome, email, nº, membro de grupo, sem acentos, maiúsculas, nomes incompletos | ✅ (`tests/excel.test.mjs` + browser) |
| 8 | Check-in completo | ✅ |
| 9 | Check-in parcial (3 adultos + 2 menores → entram 2+1 → completar depois) | ✅ |
| 10 | Check-in duplicado bloqueado ("já totalmente credenciada") | ✅ |
| 11 | 12 postos em simultâneo na mesma inscrição de 2 pessoas | ✅ exatamente 2 entradas aceites, 10 recusadas |
| 13 | Novo Excel depois de check-ins (novas, alteradas, removidas, conflito, nº repetido, linha inválida) | ✅ |
| 14 | Check-ins preservados após importação | ✅ (verificação automática: a importação é anulada se alterasse entradas) |
| 15 | Reimportar o mesmo ficheiro | ✅ 0 novas, 0 atualizadas, aviso "ficheiro já importado" |
| 16 | Inconsistências | ✅ no ficheiro real: 23 inscrições com dados em falta/inválidos + 15 grupos de possíveis duplicados |
| 17 | Inscrições manuais (com credenciação imediata; não afetadas por importações) | ✅ |
| 18 | Correção / anulação de entradas com histórico | ✅ (anular duas vezes é bloqueado) |
| — | Operador altera nomes (com registo no histórico; permissão retirável) | ✅ |
| 19 | Exportação final para Excel | ✅ colunas originais + 14 colunas novas + Resumo + Histórico + Saídas |
| 20 | Falha de ligação | ✅ operação marcada "Não registado" + botão Repetir sem duplicar (idempotência testada na base de dados) |
| 21 | Acessos não autorizados | ✅ anónimo sem acesso; operador não importa/edita/corrige; admin de outro evento não vê nada; escrita direta nas tabelas bloqueada |
| 22 | Computador, tablet, telemóvel, modo escuro | ✅ (capturas de ecrã a 1280, 820 e 390 px) |

### Revisão de segurança (16/12)
| Teste | Resultado |
|---|---|
| Conta autenticada **sem associação** ao evento: 12 operações (importar, editar, check-in, corrigir, alterar nomes, inscrição manual, movimentos, configurar evento, promover-se, eliminar dados, criar evento, escrita direta) e 6 leituras | ✅ tudo bloqueado, 0 linhas visíveis |
| Conta **desativada** (antes administradora): as mesmas 12 operações e leituras | ✅ tudo bloqueado |
| Funções de permissão nunca devolvem NULL | ✅ sempre TRUE/FALSE |
| Eliminação de dados pessoais remove nomes, emails, observações, notas, `original` e `imported` | ✅ contagens preservadas |
| Redefinição de palavra-passe: admin de evento não altera a de superadministradores, de administradores, nem de contas com acesso a eventos que não administra | ✅ 7 testes (`tests/permissions.test.mjs`) |
| Atualização de uma base já instalada com dados | ✅ inscrições e check-ins preservados |

Além disso: edições feitas pelo administrador no site são preservadas em importações seguintes (exceto se o próprio Excel alterar esse campo).

Para voltar a correr: `npm test` (leitura do Excel e pesquisa) e os scripts em `tests/sql/` (ver cabeçalho de cada um).

## Testes no site publicado (fazer antes do evento, ≈15 min)

Usar o evento **TESTE** e o ficheiro `test-data/inscricoes_TESTE_anonimizado.xlsx`.

- [ ] 1. Login de administrador
- [ ] 2. Login de operador (noutro aparelho) — só vê "Credenciação"
- [ ] 3. Importar o ficheiro de teste → confirmar 567 / 1.457
- [ ] 4–7. Pesquisar: um apelido, um email, um número, o nome de um 2.º elemento de um grupo
- [ ] 8. Check-in completo numa inscrição
- [ ] 9. Check-in parcial numa inscrição de grupo
- [ ] 10. Voltar a pesquisar a mesma inscrição → aparece "já totalmente credenciada"
- [ ] 11. Dois aparelhos com a mesma inscrição aberta → carregar ao mesmo tempo → só um consegue
- [ ] 12. Fazer check-in no telemóvel e ver os contadores do computador atualizarem sozinhos (sem recarregar)
- [ ] 13–15. Importar outra vez o mesmo ficheiro → "0 novas", check-ins preservados
- [ ] 17. Inscrição de última hora com "Credenciar imediatamente"
- [ ] 18. Histórico / Corrigir → Anular uma entrada
- [ ] Operador: ✎ Alterar nome → guardar → pesquisar pelo nome novo
- [ ] 19. Relatórios → Descarregar Excel completo → abrir no Excel
- [ ] 20. Desligar o Wi-Fi do telemóvel → aviso vermelho "SEM REDE"; voltar a ligar → volta a "Ligado"
- [ ] 21. Abrir o link numa janela anónima sem login → só aparece o ecrã de entrada
