# Testes

- `npm test` — leitura do Excel (cabeçalhos, totais), pesquisa e regras de redefinição de palavras-passe. Para testar outro ficheiro: `XLSX_FILE=caminho.xlsx npm test`.
- `tests/sql/` — cenários da base de dados (importação, check-ins, concorrência, permissões) num PostgreSQL local:
  1. `00_supabase_stub.sql` simula o esquema `auth` do Supabase; depois correr `supabase/INSTALAR_TUDO.sql`;
  2. `npm test` gera `/tmp/rows.json` a partir do Excel de teste; um script Python cria `/tmp/rows_v2.json` (versão alterada);
  3. correr `10_scenarios.sql`, `20_reimport.sql`, `30_edit_names.sql` e `40_permissions.sql` (utilizador sem associação, conta desativada, eliminação de dados) com `psql`, a partir da raiz do projeto.
- `tests/ui/` — simulador do Supabase usado apenas para testar os ecrãs no browser (`npx vite --config tests/ui/vite.mock.config.js`). **Não é usado em produção.**
- `tests/sql/run_006.sh` — migração 006 (participantes) sobre uma base antiga com credenciações; inclui concorrência real com 12 sessões em paralelo. Requer `/tmp/rows.json` (gerado a partir de `tests/ui/rows.fixture.json`).
