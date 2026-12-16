# Guia de publicação passo a passo

Tempo estimado: **30 a 40 minutos**. Faça os passos pela ordem. Não é preciso instalar nada no computador — tudo é feito no browser.

Vai precisar de guardar 4 valores durante o processo. Abra um bloco de notas para os ir colando:

| Nome | Onde aparece | É secreto? |
|---|---|---|
| `URL do projeto` | Supabase (passo 1.4) | Não |
| `Chave pública` (publishable / anon) | Supabase (passo 1.4) | Não |
| `Chave secreta` (secret / service_role) | Supabase (passo 1.4) | **SIM — nunca partilhar** |
| `Email e palavra-passe de administrador` | Criados por si (passo 1.5) | Sim |

---

## PARTE 1 — Supabase (base de dados)

### 1.1 Criar o projeto
1. Entre em **https://supabase.com/dashboard** com a sua conta.
2. Clique em **New project**.
3. Preencha:
   - **Name:** `credenciacao-eventos`
   - **Database Password:** clique em *Generate a password* e guarde-a no bloco de notas (não vai ser usada no dia a dia, mas guarde).
   - **Region:** `West EU (Ireland)` ou `Central EU (Frankfurt)`.
4. Clique em **Create new project** e aguarde 1–2 minutos até o projeto ficar pronto.

### 1.2 Criar as tabelas e regras de segurança
1. No menu da esquerda, clique em **SQL Editor**.
2. Clique em **+ New query** (ou no ícone **+**).
3. Abra o ficheiro **`supabase/INSTALAR_TUDO.sql`** (do projeto que recebeu), selecione tudo (Ctrl/Cmd + A), copie e cole no editor.
4. Clique em **Run** (canto inferior direito).
5. Deve aparecer **"Success. No rows returned"**. Se aparecer um aviso sobre "destructive operations", clique em **Run this query** — é normal (o script remove e recria regras de segurança).

### 1.3 Fechar o registo público
1. Menu da esquerda: **Authentication** → **Sign In / Providers** (em alguns painéis: *Authentication → Providers* ou *Settings*).
2. Desative **Allow new users to sign up** e clique em **Save**.
   → Assim ninguém consegue criar conta sozinho; só a equipa criada por si.
3. Ainda em **Email**, pode desativar *Confirm email* (não é necessário porque as contas são criadas já confirmadas).

### 1.4 Copiar as chaves
1. Menu da esquerda: **Project Settings** (ícone da roda dentada) → **Data API** (ou **API**).
   - Copie o **Project URL** → é o `URL do projeto` (ex.: `https://abcdxyz.supabase.co`).
2. **Project Settings → API Keys**.
   - Copie a **Publishable key** (começa por `sb_publishable_…`) **ou**, no separador *Legacy API keys*, a chave **anon public** (começa por `eyJ…`) → é a `Chave pública`.
   - Copie a **Secret key** (`sb_secret_…`) **ou**, em *Legacy*, a **service_role** (clique em *Reveal*) → é a `Chave secreta`. **Nunca a coloque no código nem a envie a ninguém.**

### 1.5 Criar o seu utilizador de administrador
1. Menu da esquerda: **Authentication** → **Users** → **Add user** → **Create new user**.
2. Introduza o seu email e uma palavra-passe forte. Marque **Auto Confirm User**. Clique em **Create user**.
3. Volte ao **SQL Editor** → **+ New query**.
4. Abra o ficheiro **`supabase/seed/primeiro_evento.sql`**, copie e cole.
5. **Substitua `O_SEU_EMAIL@exemplo.pt`** (aparece 2 vezes) pelo email que acabou de criar. Use Ctrl/Cmd + F para encontrar.
6. Clique em **Run**. No fim deve aparecer uma linha com o nome do evento, o seu email e `admin`.

✅ A base de dados está pronta.

---

## PARTE 2 — GitHub (código)

### 2.1 Criar o repositório privado
1. Entre em **https://github.com** → canto superior direito **+** → **New repository**.
2. **Repository name:** `credenciacao-eventos`
3. Selecione **Private** (obrigatório — proteção de dados).
4. Não marque nenhuma opção de README/.gitignore/licença.
5. Clique em **Create repository**.

### 2.2 Carregar os ficheiros
1. Descompacte o ZIP `credenciacao-eventos.zip` no seu computador.
2. Na página do repositório acabado de criar, clique na ligação **uploading an existing file**.
3. Abra a pasta descompactada `credenciacao-eventos`, selecione **todo o conteúdo dentro dela** (as pastas `src`, `public`, `supabase`, `netlify`, `docs`, `tests`, `test-data` e os ficheiros `package.json`, `package-lock.json`, `netlify.toml`, `index.html`, `vite.config.js`, `README.md`…) e arraste para a página do GitHub.
   - No Mac, os ficheiros que começam por ponto (`.gitignore`, `.env.example`) ficam escondidos: carregue em **Cmd + Shift + .** no Finder para os ver e arrastá-los também.
   - **Não** arraste o Excel real com os dados dos inscritos. Ele nunca deve ir para o GitHub.
4. Aguarde que todos os ficheiros carreguem, escreva em *Commit changes* "Versão inicial" e clique em **Commit changes**.
5. Confirme que no topo do repositório vê `package.json` e `netlify.toml` (e não uma pasta `credenciacao-eventos` com tudo lá dentro). Se ficou tudo dentro de uma pasta, apague o repositório (Settings → Delete) e repita arrastando o *conteúdo* da pasta.

---

## PARTE 3 — Netlify (publicação)

### 3.1 Ligar ao GitHub
1. Entre em **https://app.netlify.com**.
2. **Add new site** (ou *Add new project*) → **Import an existing project** → **GitHub**.
3. Autorize o Netlify a aceder ao GitHub. Se o repositório não aparecer, clique em *Configure the Netlify app on GitHub* e dê acesso ao repositório `credenciacao-eventos`.
4. Selecione o repositório `credenciacao-eventos`.

### 3.2 Definições e variáveis
1. Na página de configuração, os campos de build já vêm preenchidos pelo ficheiro `netlify.toml` (Build command `npm run build`, Publish directory `dist`). Não altere.
2. Clique em **Add environment variables** (ou *Show advanced → New variable*) e adicione as 4 variáveis:

| Key | Value |
|---|---|
| `VITE_SUPABASE_URL` | o `URL do projeto` |
| `VITE_SUPABASE_ANON_KEY` | a `Chave pública` |
| `SUPABASE_URL` | o `URL do projeto` (outra vez) |
| `SUPABASE_SERVICE_ROLE_KEY` | a `Chave secreta` — marque *Contains secret values* se aparecer a opção |

3. Clique em **Deploy**. Aguarde 1–2 minutos até o estado ficar **Published**.

> Se já tinha feito o deploy antes de adicionar as variáveis: **Site configuration → Environment variables** → adicionar → depois **Deploys → Trigger deploy → Deploy site**.

### 3.3 Dar um nome ao endereço
1. **Site configuration** (ou *Project configuration*) → **General → Site details → Change site name**.
2. Escreva, por exemplo, `credenciacao-natal-alcantara` → **Save**.
3. O link final fica: **https://credenciacao-natal-alcantara.netlify.app** — é este que partilha com a equipa.

### 3.4 (Recomendado) Indicar o endereço ao Supabase
Supabase → **Authentication → URL Configuration → Site URL** → cole o link do Netlify → **Save**.

---

## PARTE 4 — Primeiro acesso e testes (≈15 min)

> Regra: validar primeiro com dados de teste e só depois importar os dados reais.

1. Abra o link do Netlify, entre com o email e palavra-passe de administrador.
2. **Criar evento de teste:** Configurações → *Novo evento* → **Criar novo evento** → nome `TESTE`. A aplicação muda para esse evento.
3. **Importar Excel → arraste `test-data/inscricoes_TESTE_anonimizado.xlsx`** (dados fictícios). Veja a pré-visualização (567 inscrições, 1.457 participantes) → **Confirmar importação**.
4. **Operadores → Adicionar operador**: crie uma conta de operador para si mesmo com outro email (ex.: `seuemail+posto1@…`). Copie as credenciais.
5. Abra o link num **telemóvel** e entre com a conta de operador. No computador fique como administrador.
6. Faça os testes da lista em `docs/TESTES.md` (secção "Testes no site publicado"). Os mais importantes:
   - pesquisar um nome no telemóvel, fazer check-in e ver o contador do computador mudar sozinho;
   - tentar credenciar a mesma inscrição nos dois aparelhos ao mesmo tempo;
   - desligar o Wi-Fi do telemóvel e ver o aviso "SEM INTERNET";
   - reimportar o mesmo ficheiro e confirmar "0 novas".
7. Quando tudo estiver bem: menu do utilizador (círculo laranja) → **Mudar de evento** → escolha **Concerto de Natal com Diogo Piçarra**.
8. **Importar Excel →** arraste o **Excel real** → confira os totais (567 / 1.187 / 270 / 1.457) → **Confirmar importação**.
9. Crie as contas dos operadores reais neste evento (Operadores → Adicionar operador). Para quem precisa de adicionar convidados ou corrigir entradas, marque as respetivas opções.
10. **Relatórios → Lista de contingência → Imprimir/PDF**: imprima 1–2 cópias antes de abrir portas.

Para apagar o evento de teste no fim (opcional), no SQL Editor do Supabase:
```sql
delete from public.events where name = 'TESTE';
```

---

## Atualizar uma base de dados já instalada
Sempre que receber uma versão nova do projeto, no **SQL Editor** do Supabase execute de novo o **`supabase/INSTALAR_TUDO.sql`** completo. É seguro: não apaga inscrições, check-ins nem utilizadores, apenas atualiza tabelas, funções e regras de segurança. Depois substitua os ficheiros no GitHub — o Netlify publica sozinho.

## Atualizações futuras
- **Novo Excel do cliente:** só no site (Importar Excel). Não é preciso GitHub nem Netlify.
- **Alteração ao código:** editar no GitHub → o Netlify publica sozinho em 1–2 minutos.
- **Plano gratuito do Supabase:** projetos sem atividade durante 7 dias são pausados. Antes de um novo evento, entre no painel do Supabase e clique em *Restore project* se for o caso.
