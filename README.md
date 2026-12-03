# VeloVenda v1 — como colocar no ar

**No ar:** https://benedetigames.github.io/velovenda/ · **Demonstração:** https://benedetigames.github.io/velovenda/?demo

São 3 arquivos:

- `index.html`: o app inteiro, num arquivo só.
- `schema.sql`: a estrutura do banco, já com a segurança por vendedor (projeto novo).
- `sql/002_arquivos.sql`: migração dos documentos no Google Drive (para quem já tinha rodado o schema antes).
- `GUIA.md`: este passo a passo.

> **Testar antes de configurar:** abra o `index.html` no navegador. Com a configuração em branco, ele entra no **modo demonstração**, com o vendedor fictício Carlos e 15 vendas no mês. Esses dados ficam salvos só naquele navegador.

---

## 1. Criar o projeto no Supabase

1. Em supabase.com, clique em **New project**.
   - Nome: `velovenda`
   - Região: **South America (São Paulo)**
   - Plano: Free (dá conta da fase de teste)
   - Anote a senha do banco.
2. Vá em **SQL Editor → New query**, cole o conteúdo de `schema.sql` e clique em **Run**. Pode rodar de novo sem problema.
3. Vá em **Project Settings → API** e copie:
   - a **Project URL** (`https://xxxx.supabase.co`)
   - a chave **anon public** ou **publishable**. Ela pode ficar no navegador; quem protege os dados é a segurança do banco (RLS).

## 2. Login com Google

**No Google Cloud** (console.cloud.google.com):

1. Crie um projeto chamado `VeloVenda`.
2. Abra **Google Auth Platform** e configure:
   - **Branding:** nome do app (VeloVenda) e e-mail de suporte.
   - **Audience:** External. Enquanto o app estiver em *Testing*, só entra quem estiver em **Test users**. Adicione o seu e-mail e o dos vendedores do teste.
   - **Data Access:** só os escopos básicos `openid`, `email` e `profile`. Não precisa de nada sensível.
3. Em **Clients → Create client**, escolha o tipo **Web application** e preencha:
   - **Authorized JavaScript origins:** o endereço do site, sem caminho. Exemplo: `https://benedetigames.github.io`.
   - **Authorized redirect URIs:** o callback do Supabase, `https://xxxx.supabase.co/auth/v1/callback`. Ele aparece pronto para copiar na tela do provedor Google, no Supabase.
4. Copie o **Client ID** e o **Client Secret**.

**No Supabase:**

5. Vá em **Authentication → Providers → Google**, ative, cole o Client ID e o Client Secret e salve.
6. Vá em **Authentication → URL Configuration** e preencha:
   - **Site URL:** o endereço do app. Exemplo: `https://benedetigames.github.io/velovenda/`.
   - **Redirect URLs:** o mesmo endereço.

## 3. Configurar o app

Abra o `index.html` num editor e preencha o bloco `CONFIG` no começo do script:

```js
const CONFIG = {
  SUPABASE_URL: 'https://xxxx.supabase.co',
  SUPABASE_ANON_KEY: 'sua-chave-anon-ou-publishable',
};
```

## 4. Publicar

**GitHub Pages**, junto com o Supabase, como no VeloDoc:

1. Crie um repositório `velovenda`, suba o `index.html` e ative em **Settings → Pages → Deploy from branch → main**.
2. O endereço fica `https://benedetigames.github.io/velovenda/`.
3. No plano grátis do GitHub, o Pages exige repositório **público**, ou seja, o código fica visível. Os dados não ficam: estão protegidos no banco.

Se quiser o código fechado, use uma hospedagem estática que aceite repositório privado ou upload direto, como Netlify ou Cloudflare Pages.

Mesmo com o modo real configurado, a demonstração continua acessível em `…/velovenda/?demo`.

## 5. Primeiro acesso

1. Abra o endereço e clique em **Entrar com Google**.
2. Na tela de boas-vindas, preencha nome, loja e a regra de comissão do carro.
3. Cada vendedor que entrar ganha automaticamente o próprio perfil e uma assinatura **beta**. Um vendedor nunca enxerga os dados do outro.

## Cuidados no plano Free do Supabase

- **Sem backup automático:** use **Configurações → Baixar cópia completa** de vez em quando. O arquivo é um JSON com tudo.
- **Pausa por falta de uso:** o projeto pausa depois de 1 semana sem uso. É só reativar no painel do Supabase.
- **Lançamento pago:** quando lançar a versão paga, passe para o plano Pro, que tem backup diário e não pausa.

## O que tem na v1

- **Painel do mês:**
  - atendimentos, vendas, conversão, valor vendido e ticket médio
  - comissão estimada, separada em carro, acessórios e documentação
  - documentação e acessórios (vendidas, perdidas e adesão)
  - pendências de entrega e recontatos
  - gráfico dos últimos 6 meses e tabela de vendas
- **Clientes:** busca e ficha em abas.
  - **Cliente:** dados pessoais e histórico de atendimentos.
  - **Carro comprado:** 0km ou seminovo, chassi, acessórios, documentação, entrega em 6 etapas e comissão calculada na hora. Aceita várias compras do mesmo cliente.
  - **Carro da troca.**
  - **Arquivos:** fotos e PDFs do cliente (CNH, comprovantes, CRLV da troca...) guardados no Google Drive do próprio vendedor, na pasta VeloVenda › nome do cliente. Foto pela câmera no celular, reduzida automaticamente antes de enviar.
- **Atendimentos:**
  - Cadastro rápido, com o botão + no celular.
  - Status: em negociação, perdido (com motivo) ou vendeu.
  - Lembrete de recontato com botão de WhatsApp.
  - Quem não comprou fica salvo, com opção de lembrete para voltar a falar com o cliente.
- **Comissão:**
  - Carro: regra fixa nas Configurações, em % do valor ou valor fixo por venda.
  - Acessórios e documentação: o vendedor digita a comissão em cada venda.
- **Configurações:**
  - Recalcular a comissão do carro nas vendas do mês.
  - Exportar os dados (JSON e planilha CSV).

## Documentos no Google Drive

- No Google Cloud do projeto: **Google Drive API** ativada e escopo `drive.file` em Acesso a dados (não confidencial, sem verificação).
- No `index.html`, `CONFIG.GOOGLE_CLIENT_ID` com o ID do cliente OAuth (o mesmo do login).
- O app só enxerga os arquivos e pastas que ele mesmo criou no Drive do vendedor. No banco fica só a referência (nome, categoria, ID do arquivo).

## Assinatura, afiliados e painel (migração 003)

Rode `sql/003_assinaturas.sql` no SQL Editor (pode rodar de novo sem estragar nada).

- **Convidados:** acesso grátis sem prazo enquanto for beta. No painel, ao preencher a data de lançamento, eles ficam grátis até 2 anos depois dela. Cada convidado vira afiliado com um código (BRUNO, FABIO…).
- **Quem chega sem convite:** teste grátis (7 dias, ajustável). Depois, escolhe um plano: mensal, anual ou 2 anos (preços na tabela `config`, editáveis no painel).
- **Acesso vencido:** o vendedor continua vendo e baixando os próprios dados, mas não cria, altera nem apaga nada (regras do banco).
- **Afiliados:** link `…/velovenda/?ref=CODIGO`. Quem entra por ele fica ligado ao afiliado, que ganha a % da `config` (10%) de cada pagamento aprovado. O afiliado vê indicados e valores em "Indique e ganhe" e informa a chave Pix.
- **Painel (menu Administração, só para quem está na tabela `admins`):** vendedores, situação, validade, convites por e-mail, Pix recebido fora do Mercado Pago, comissões a pagar e preços. Clientes, atendimentos e vendas continuam visíveis só para o próprio vendedor.

### Mercado Pago (Checkout Pro, API de Orders)

Funções em `supabase/functions/`:
- `pagamento-criar`: o app chama com o login do vendedor; o preço vem do banco; cria uma order (`POST /v1/orders`, tipo online) e devolve o `checkout_url`.
- `pagamento-webhook`: recebe o aviso do Mercado Pago (evento Order), confere a order na API (`GET /v1/orders/{id}`) e, se estiver `processed`, chama `processar_pagamento` (estende o acesso e lança a comissão). A mesma order nunca é contada duas vezes.
- Reforço: quando o vendedor volta do checkout (`?pg=ok&order_id=…`), o app pede ao `pagamento-webhook` para conferir aquela order; e, ao abrir o app, confere a última order aberta naquele aparelho (guardada por 3 dias). Assim o acesso é liberado mesmo se o aviso do Mercado Pago atrasar ou não chegar. No ambiente de teste o Mercado Pago não mandou aviso nenhum; a API de Orders recusa `config.notification_url`, então o aviso depende da configuração no painel.

Configuração:
1. Mercado Pago Developers → Suas integrações → aplicação **VeloVenda** (Checkout Pro, API de Orders). Copie o **Access Token** (teste para testar, produção para valer).
   Em **Configuração de webhooks** (teste e produção): URL `https://kmexaogtgixhvsjolzdm.supabase.co/functions/v1/pagamento-webhook`, evento **Order (Mercado Pago)**.
2. Supabase → Edge Functions → Secrets: `MP_ACCESS_TOKEN` = o token. Opcional: `MP_WEBHOOK_SECRET` = a assinatura secreta da seção Webhooks da aplicação.
3. Publique as duas funções com **Verify JWT desligado** (a função `pagamento-criar` confere o login por conta própria; o webhook é chamado pelo Mercado Pago).
4. Opcional: `APP_URL` se o endereço do app mudar (padrão `https://benedetigames.github.io/velovenda/`).

## Próxima versão (sugestão)

- Agenda de entregas no Google Agenda, com avisos ao cliente, despachante e acessórios.
- Assinatura mensal recorrente no cartão (hoje cada mês é pago à parte).
