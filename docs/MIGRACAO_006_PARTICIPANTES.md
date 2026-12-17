# Migração 006 — Credenciação individual por participante

## O que muda
- Cada lugar de uma inscrição passa a ser um **participante** (tabela `participants`), com nome, estado (pendente/credenciado), hora de entrada e operador.
- Convidados sem nome aparecem como «Convidado 1», «Convidado 2»… e o nome pode ser introduzido no momento da credenciação. Fica guardado na base de dados, associado à inscrição original, **sem alterar o número de lugares**.
- Nova área **Participantes** (administradores e operadores): lista geral com pesquisa, filtros por estado e exportação Excel (só administradores).
- Os contadores existentes (`adults_checked`, `minors_checked`) continuam a ser mantidos — Dashboard, Relatórios e exportações continuam a funcionar.

## Garantias sobre os dados existentes
- **Nada é apagado.** Inscrições, check-ins, histórico, importações e utilizadores ficam intactos. A migração só cria a tabela `participants`, a coluna `checkins.participant_ids` e substitui funções.
- Credenciações anteriores (feitas por quantidade) passam a lugares **«Entrada anterior (sem nome)»**, com a hora e o operador reais do histórico. **Não é atribuído nenhum nome a essas entradas.** Se a pessoa for identificada, um operador pode introduzir o nome depois.
- Nas inscrições sem entradas anteriores, os nomes do Excel são distribuídos pelos lugares (ex.: «Ana Silva, Rui Costa» → 2 nomes). Quando o texto tem mais nomes do que lugares (ambíguo), nenhum nome é atribuído automaticamente — o texto original continua visível.
- Testado numa cópia local com 567 inscrições e credenciações antigas: contagens, operações e pessoas credenciadas idênticas antes e depois (`tests/sql/run_006.sh`). Execução: < 1 segundo.

## Como aplicar (≈ 5 minutos)
1. **Cópia de segurança**: Relatórios → *Descarregar Excel completo* (e, se o plano o permitir, Supabase → Database → Backups).
2. Supabase → **SQL Editor** → *New query* → colar **todo** o ficheiro `supabase/migrations/006_participants.sql` → **Run**. Deve terminar sem erros (avisos «already exists, skipping» são normais). Pode ser executado mais do que uma vez.
3. Verificação (colar e correr; deve devolver `0`):
   ```sql
   select count(*) from registrations r where
     (select count(*) from participants p where p.registration_id = r.id and p.checked_in_at is not null) <> r.adults_checked + r.minors_checked
     or (select count(*) from participants p where p.registration_id = r.id) <> r.adults_total + r.minors_total;
   ```
4. Aprovar e fazer *merge* do Pull Request → o Netlify publica automaticamente.
5. **Recarregar a página em todos os postos** (tablets/telemóveis), para usarem a nova versão.

### Ordem e compatibilidade
- **Migração primeiro, site depois.** Entre os dois passos, a versão antiga do site continua a funcionar (as funções antigas foram mantidas e passam a atualizar também os participantes; entradas parciais feitas pela versão antiga ficam «sem nome»).
- Se o site novo for publicado antes da migração, funciona em **modo de reserva** (credenciação por quantidade, como antes) até a migração ser aplicada e a página recarregada.

### Reverter (só se necessário)
O site antigo funciona com a base de dados migrada: basta voltar a publicar a versão anterior no Netlify (Deploys → versão anterior → *Publish deploy*). Não é preciso desfazer a migração.

## Erro 504 — causa provável e correções
Não há acesso aos registos do servidor a partir deste repositório, por isso a causa não pôde ser confirmada. O 504 do Supabase corresponde normalmente a um pedido cancelado por **tempo excedido** (limite de ~8 s por pedido) — tipicamente à espera de bloqueios. Pontos identificados e corrigidos:
- A **pré-visualização da importação** bloqueava todas as inscrições do evento enquanto corria, fazendo esperar (ou ficar à espera de) as credenciações dos postos. Agora só a importação confirmada bloqueia.
- As operações passam a ter um **limite de espera por bloqueio** (6 s nas credenciações, 10 s na importação): em vez de um 504 sem explicação, o posto mostra «servidor ocupado — Repetir», e repetir nunca duplica.
- As **políticas de leitura (RLS)** verificavam as permissões linha a linha (várias consultas por linha). Agora a lista de eventos do utilizador é calculada uma vez por consulta — mesmas regras, muito menos trabalho, também no tempo real.
- A **recarga completa de segurança** passou de 1 em 1 minuto para 5 em 5 minutos quando o tempo real está ligado (continua a 1 minuto se o tempo real falhar), reduzindo a carga com muitos postos.

Se o 504 voltar a aparecer: Supabase → *Logs* → *API / Postgres*, procurar «canceling statement due to statement timeout» e a função envolvida.

## Permissões
| Ação | Operador | Operador com «alterar nomes» | Administrador |
|---|---|---|---|
| Credenciar participantes | ✅ | ✅ | ✅ |
| Introduzir nome de convidado sem nome | ✅ | ✅ | ✅ |
| Alterar/apagar um nome já existente | ❌ | ✅ | ✅ |
| Anular entrada de um participante | só com «corrigir» | só com «corrigir» | ✅ |
| Lista geral de participantes | ✅ | ✅ | ✅ |
| Exportar lista para Excel | ❌ | ❌ | ✅ |

## Testes
- `PGHOST=… tests/sql/run_006.sh` — atualização de uma base antiga com dados; nomes; credenciação individual e em grupo; duplicado bloqueado; idempotência; **12 postos em simultâneo no mesmo participante → 1 aceite, 11 recusados**; permissões (operador, intruso, anónimo); anulações; versão antiga do site; edição de totais; inscrição manual; reimportação (nomes manuais e credenciações preservados, sem duplicados); eliminação de dados pessoais.
- Os testes SQL anteriores (`10`–`40`) continuam a passar sobre `INSTALAR_TUDO.sql`.
- Interface testada em browser (1280, 820 e 390 px) com o simulador `tests/ui/`.

## Migração 007 — nomes da inscrição nos lugares pendentes
**Problema corrigido:** em inscrições que já tinham entradas registadas por quantidade, os lugares pendentes apareciam como «Convidado 1», «Convidado 2», mesmo havendo nomes na inscrição.

**Regra nova:** os nomes da inscrição que ainda não estão atribuídos passam para os lugares pendentes **sempre que se sabe quem falta**. Exemplo: inscrição com 4 nomes, 2 entradas anteriores identificadas (Inês, Mónica) → os 2 lugares pendentes ficam «Raquel Correia» e «Francisco Leite». É recalculado sempre que um operador identifica uma entrada anterior.
Quando não se sabe (ex.: 4 nomes livres e só 2 lugares pendentes porque as entradas anteriores não têm nome), nada é atribuído automaticamente; o operador vê os nomes da inscrição como botões e escolhe com um toque.

**Como aplicar:** Supabase → SQL Editor → New query → colar `supabase/migrations/007_names_pending.sql` → Run (o aviso de operações «destrutivas» pode surgir; a migração só altera nomes de lugares **pendentes** vindos da inscrição — nunca credenciações nem nomes introduzidos no local). Depois correr a consulta de verificação acima (deve dar `0`), aprovar o PR e recarregar os postos.
