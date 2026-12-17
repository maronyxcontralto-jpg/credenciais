# Plataforma de Credenciação de Eventos

Aplicação web para gestão de inscrições e credenciação à entrada de eventos, com sincronização em tempo real entre vários postos.

**Primeiro evento:** Concerto de Natal com Diogo Piçarra — 17 de dezembro de 2026, 16h30–20h00, Pavilhão Desportivo da Ajuda (Fundação Galp · Junta de Freguesia de Alcântara).

## Documentação
- 📘 [`docs/GUIA_PUBLICACAO.md`](docs/GUIA_PUBLICACAO.md) — configuração passo a passo de Supabase, GitHub e Netlify
- 🎟 [`docs/DIA_DO_EVENTO.md`](docs/DIA_DO_EVENTO.md) — procedimento da equipa e plano de contingência
- 🧪 [`docs/TESTES.md`](docs/TESTES.md) — testes executados e checklist no site publicado
- 👥 [`docs/MIGRACAO_006_PARTICIPANTES.md`](docs/MIGRACAO_006_PARTICIPANTES.md) — credenciação individual por participante (como aplicar a migração)
- 🔁 [`docs/NOVOS_EVENTOS_E_BACKUP.md`](docs/NOVOS_EVENTOS_E_BACKUP.md) — novos eventos, backup e recuperação

## Tecnologia
- **React 18 + Vite 5** (frontend) · **Supabase** (PostgreSQL, autenticação, Realtime, Row Level Security) · **Netlify** (alojamento + 1 função de servidor para gestão de contas) · **SheetJS** (leitura e escrita de Excel no browser).

## Funcionalidades
- Credenciação individual por participante: cada pessoa com nome, estado, hora de entrada e operador; nomes de convidados introduzidos no momento; seleção de várias pessoas; lista geral de participantes com pesquisa, filtros e exportação.
- Credenciação: pesquisa instantânea (nomes de qualquer participante, menores, email, nº), sem acentos/maiúsculas, check-in completo ou parcial, botões grandes, atalhos de teclado.
- Validação no servidor: operações atómicas com bloqueio de linha, impossível exceder o inscrito, idempotência (repetir após falha de rede não duplica).
- Importação inteligente do Excel: pré-visualização, novas/atualizadas/conflitos/duplicados/possíveis cancelamentos, preservação de check-ins e de inscrições manuais, transação única, reimportação sem duplicados, fusão que preserva correções feitas no site.
- Dashboard em tempo real: indicadores, adesão, evolução das entradas, distribuição por tipo, lotação autorizada, alertas e ocupação (saídas/reentradas).
- Operadores podem alterar nomes a pedido (permissão por operador, com registo no histórico).
- Inscrições de última hora, histórico permanente, correções/anulações, edição com auditoria.
- Exportação Excel (colunas originais + resultados + resumo + histórico) e lista de contingência imprimível.
- Permissões: administrador / operador (com permissões extra opcionais), por evento, aplicadas na base de dados.
- Multi-evento: dados separados por evento; identidade visual guardada na base de dados (não no código).

## Estrutura
```
src/
  App.jsx                 autenticação, escolha de evento, rotas e permissões
  lib/supabase.js         cliente Supabase e chamadas às funções (RPC)
  lib/EventContext.jsx    dados do evento, sincronização em tempo real, estado da ligação
  lib/search.js           pesquisa e estados
  lib/excel.js            leitura e normalização do Excel
  lib/export.js           exportações
  pages/                  Credenciação, Dashboard, Inscrições, Importar, Relatórios, Operadores, Configurações
  components/             cartão de inscrição, histórico, inscrição manual, UI
supabase/
  INSTALAR_TUDO.sql       instalação completa (= migrations/001..007)
  migrations/             esquema, funções, importação, tempo real
  seed/primeiro_evento.sql
netlify/functions/manage-users.mjs   criação de contas (usa a chave secreta só no servidor)
public/events/natal-alcantara-2026/  logótipos do evento
test-data/                Excel de teste ANONIMIZADO (nomes e emails fictícios)
tests/                    testes (Excel/pesquisa, SQL, interface)
```

## Desenvolvimento local (opcional)
```bash
npm install
cp .env.example .env    # preencher VITE_SUPABASE_URL e VITE_SUPABASE_ANON_KEY
npm run dev
npm test
```

## Proteção de dados
- Repositório **privado**; Excel real nunca entra no repositório (`.gitignore` bloqueia `.xlsx`, exceto o ficheiro de teste anonimizado).
- Sem dados pessoais no código. A lista só é acessível após login e apenas aos membros do evento (RLS).
- A chave secreta do Supabase existe apenas nas variáveis do Netlify (função de servidor), nunca no browser.
- Sem registo público de utilizadores.
- Eliminação administrativa dos dados pessoais em Configurações.
