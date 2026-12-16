# Novos eventos, backup e recuperação

## Criar um novo evento (sem alterar código)
1. Entrar como superadministrador (o utilizador criado no `primeiro_evento.sql`).
2. **Configurações → Novo evento → Criar novo evento** → indicar o nome.
3. No novo evento, em **Configurações**: data, horário, local, lotação, cores, logótipos e tipografia.
4. **Importar Excel** com a lista do novo evento (folha "Inscrições Limpo" ou, se não existir, a primeira folha com os cabeçalhos reconhecidos).
5. **Operadores**: criar/associar as contas da equipa. Uma conta pode estar em vários eventos; ao entrar escolhe o evento.

Cada evento tem inscrições, check-ins, operadores, importações e relatórios completamente separados (garantido pelas regras de segurança da base de dados).

### Logótipos de um novo evento
- Opção simples: colocar os ficheiros PNG (brancos/transparentes) em `public/events/<nome-do-evento>/` no GitHub (o Netlify publica sozinho) e indicar o caminho em Configurações, ex.: `/events/novo-evento/logo.png | Nome do cliente`.
- Também funciona qualquer endereço de imagem público (https://…).

### Tipografia
A tipografia **Ping L** (Typotheque) é comercial. Não foi incluída nos ficheiros do site porque a licença para web não está confirmada. A aplicação usa a Ping L quando está instalada no aparelho e, caso contrário, a **Figtree** (gratuita, visualmente próxima).
Se a agência tiver licença web da Ping L: converter os .otf para .woff2, colocá-los em `public/fonts/` com os nomes `PingL-Regular.woff2`, `PingL-Medium.woff2`, `PingL-Bold.woff2` e retirar a linha `public/fonts/*.woff*` do `.gitignore`.

## Estrutura de dados (resumo)
- `events` — um registo por evento (identidade visual em `theme`, opções em `settings`).
- `event_members` — quem tem acesso a cada evento e com que permissões.
- `registrations` — inscrições (ID interno permanente + "Número" do Excel; linha original guardada em `original`).
- `checkins` — histórico permanente de entradas e correções (nunca é apagado).
- `movements` — saídas e reentradas.
- `imports` — histórico de importações com resumo.
- `registration_changes` — histórico de edições.

Funcionalidades preparadas para fases seguintes: QR codes individuais (basta gerar um código a partir do ID interno e pesquisar por ele), campos dinâmicos (a linha original completa do Excel já fica guardada), relatórios avançados (todo o histórico tem data, hora e operador).

## Backup
- **Durante o evento:** a cada 1–2 horas, **Relatórios → Descarregar Excel completo** (é um backup completo legível).
- **Base de dados:** o plano gratuito do Supabase não inclui backups automáticos recuperáveis pelo painel. Para backup técnico: Supabase → **Database → Backups** (planos pagos) ou, no SQL Editor, exportar as tabelas em CSV (botão *Export* nos resultados de `select * from registrations`).

## Recuperação
| Problema | Solução |
|---|---|
| Site não abre | Netlify → Deploys: verificar se o último está *Published*. Se não, *Trigger deploy*. |
| "Configuração em falta" | Faltam variáveis de ambiente no Netlify (ver guia, passo 3.2) → *Trigger deploy*. |
| Operador esqueceu a palavra-passe | Operadores → **Nova palavra-passe**. Um administrador de evento só pode fazê-lo para operadores que pertençam apenas a eventos que ele administra; para administradores, só o superadministrador. |
| Administrador esqueceu a palavra-passe | Supabase → Authentication → Users → (utilizador) → *Send password recovery* ou apagar e recriar com o mesmo email e voltar a correr o `primeiro_evento.sql`. |
| Entrada registada por engano | Pesquisar → Histórico / Corrigir → **Anular**. |
| Importação com problema | As importações nunca apagam nada. Corrigir o Excel e importar de novo; ou editar a inscrição em **Inscrições**. |
| Gestão de operadores dá erro "função indisponível" | Confirmar `SUPABASE_SERVICE_ROLE_KEY` e `SUPABASE_URL` no Netlify. Alternativa: criar o utilizador no Supabase (Authentication → Add user) e associá-lo em SQL: `insert into event_members (event_id, user_id, role) select e.id, p.id, 'operator' from events e, profiles p where e.slug='natal-alcantara-2026' and p.email='email@exemplo.pt';` |
| Projeto Supabase pausado | Painel Supabase → *Restore project* (acontece após 7 dias sem uso no plano gratuito). |
