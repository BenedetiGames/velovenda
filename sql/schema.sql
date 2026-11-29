-- =====================================================================
-- VeloVenda v1 — estrutura do banco (Supabase / PostgreSQL)
-- Como usar: Supabase > SQL Editor > New query > colar tudo > Run.
-- Pode rodar num projeto novo e vazio.
--
-- Segurança: cada vendedor só enxerga e altera as PRÓPRIAS linhas
-- (Row Level Security). Não existe nenhuma regra de acesso de administrador
-- nas tabelas de dados (clientes, atendimentos, vendas).
-- =====================================================================

-- gen_random_uuid() já vem no PostgreSQL (13+), sem extensão extra.

-- ---------------------------------------------------------------------
-- Perfil do vendedor + regra de comissão do CARRO (cada um configura a sua).
-- A comissão de acessórios e de documentação é digitada em cada venda.
-- ---------------------------------------------------------------------
create table if not exists public.perfis (
  id               uuid primary key references auth.users(id) on delete cascade,
  nome             text,
  loja             text,
  telefone         text,
  com_carro_tipo   text not null default 'percentual' check (com_carro_tipo in ('percentual','fixo')),
  com_carro_valor  numeric(12,4) not null default 0 check (com_carro_valor >= 0),
  onboarding_ok    boolean not null default false,
  criado_em        timestamptz not null default now(),
  atualizado_em    timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Clientes (aba "Cliente")
-- ---------------------------------------------------------------------
create table if not exists public.clientes (
  id             uuid primary key default gen_random_uuid(),
  vendedor_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  nome           text not null check (length(trim(nome)) > 0),
  cpf            text,
  telefone       text,
  email          text,
  nascimento     date,
  endereco       text,
  origem         text,
  observacoes    text,
  criado_em      timestamptz not null default now(),
  atualizado_em  timestamptz not null default now()
);
create index if not exists clientes_vendedor_nome on public.clientes (vendedor_id, nome);

-- ---------------------------------------------------------------------
-- Atendimentos (cada visita/negociação; base da taxa de conversão)
-- ---------------------------------------------------------------------
create table if not exists public.atendimentos (
  id             uuid primary key default gen_random_uuid(),
  vendedor_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  cliente_id     uuid not null references public.clientes(id) on delete cascade,
  data           date not null default current_date,
  interesse      text,
  status         text not null default 'negociando' check (status in ('negociando','vendido','perdido')),
  motivo_perda   text,
  recontato_em   date,
  nota           text,
  criado_em      timestamptz not null default now(),
  atualizado_em  timestamptz not null default now()
);
create index if not exists atend_vendedor_data on public.atendimentos (vendedor_id, data);
create index if not exists atend_vendedor_recontato on public.atendimentos (vendedor_id, status, recontato_em);

-- ---------------------------------------------------------------------
-- Vendas (aba "Carro comprado" + aba "Carro da troca")
-- A comissão do carro é gravada no momento da venda (com_carro), para que
-- mudar a regra depois não altere o histórico sem o vendedor querer.
-- ---------------------------------------------------------------------
create table if not exists public.vendas (
  id               uuid primary key default gen_random_uuid(),
  vendedor_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  cliente_id       uuid not null references public.clientes(id) on delete cascade,
  data_venda       date not null default current_date,
  -- carro comprado
  carro_tipo       text not null default '0km' check (carro_tipo in ('0km','seminovo')),
  marca            text,
  modelo           text,
  versao           text,
  cor              text,
  ano              text,
  chassi           text,
  placa            text,
  valor            numeric(12,2) not null default 0 check (valor >= 0),
  -- acessórios ("perdido" = não comprou nada)
  acess_comprou    boolean not null default false,
  acess_descricao  text,
  acess_valor      numeric(12,2) not null default 0 check (acess_valor >= 0),
  -- documentação ("fora" = cliente vai fazer fora = perdida)
  doc_status       text not null default 'conosco' check (doc_status in ('conosco','fora')),
  -- entrega: 1 venda fechada, 2 docs recebidos, 3 acessórios instalados,
  --          4 doc/placa prontos, 5 entrega agendada, 6 entregue
  entrega_prevista date,
  etapa            smallint not null default 1 check (etapa between 1 and 6),
  -- comissão: carro calculado pela regra do perfil (foto do momento);
  -- acessórios e documentação digitados pelo vendedor em cada venda
  com_carro        numeric(12,2) not null default 0 check (com_carro >= 0),
  com_acess        numeric(12,2) not null default 0 check (com_acess >= 0),
  com_doc          numeric(12,2) not null default 0 check (com_doc >= 0),
  -- carro da troca
  troca_tem        boolean not null default false,
  troca_veiculo    text,
  troca_ano        text,
  troca_placa      text,
  troca_chassi     text,
  troca_km         integer check (troca_km is null or troca_km >= 0),
  troca_valor      numeric(12,2) check (troca_valor is null or troca_valor >= 0),
  troca_situacao   text check (troca_situacao is null or troca_situacao in ('quitado','financiado')),
  troca_obs        text,
  observacoes      text,
  criado_em        timestamptz not null default now(),
  atualizado_em    timestamptz not null default now()
);
create index if not exists vendas_vendedor_data on public.vendas (vendedor_id, data_venda);
create index if not exists vendas_vendedor_etapa on public.vendas (vendedor_id, etapa);
create index if not exists vendas_cliente on public.vendas (cliente_id);

-- ---------------------------------------------------------------------
-- Assinatura (o vendedor só LÊ a própria; quem altera é o seu painel
-- administrativo, com a chave de serviço — nunca pelo app do vendedor)
-- ---------------------------------------------------------------------
create table if not exists public.assinaturas (
  vendedor_id    uuid primary key references auth.users(id) on delete cascade,
  status         text not null default 'beta' check (status in ('beta','teste','ativa','atrasada','cancelada','cortesia')),
  plano          text,
  valido_ate     date,
  atualizado_em  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- atualizado_em automático
-- ---------------------------------------------------------------------
create or replace function public.tocar_atualizado_em()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.atualizado_em := now();
  return new;
end $$;

drop trigger if exists t_perfis_upd on public.perfis;
create trigger t_perfis_upd before update on public.perfis for each row execute function public.tocar_atualizado_em();
drop trigger if exists t_clientes_upd on public.clientes;
create trigger t_clientes_upd before update on public.clientes for each row execute function public.tocar_atualizado_em();
drop trigger if exists t_atend_upd on public.atendimentos;
create trigger t_atend_upd before update on public.atendimentos for each row execute function public.tocar_atualizado_em();
drop trigger if exists t_vendas_upd on public.vendas;
create trigger t_vendas_upd before update on public.vendas for each row execute function public.tocar_atualizado_em();

-- ---------------------------------------------------------------------
-- Novo usuário (primeiro login com Google): cria perfil e assinatura beta
-- ---------------------------------------------------------------------
create or replace function public.novo_usuario()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.perfis (id, nome)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email, '@', 1))
  )
  on conflict (id) do nothing;

  insert into public.assinaturas (vendedor_id, status)
  values (new.id, 'beta')
  on conflict (vendedor_id) do nothing;

  return new;
end $$;

drop trigger if exists ao_criar_usuario on auth.users;
create trigger ao_criar_usuario
  after insert on auth.users
  for each row execute function public.novo_usuario();

-- ---------------------------------------------------------------------
-- Row Level Security: cada vendedor só vê o que é dele
-- ---------------------------------------------------------------------
alter table public.perfis       enable row level security;
alter table public.clientes     enable row level security;
alter table public.atendimentos enable row level security;
alter table public.vendas       enable row level security;
alter table public.assinaturas  enable row level security;

drop policy if exists perfil_ler on public.perfis;
drop policy if exists perfil_criar on public.perfis;
drop policy if exists perfil_editar on public.perfis;
create policy perfil_ler    on public.perfis for select to authenticated using (id = (select auth.uid()));
create policy perfil_criar  on public.perfis for insert to authenticated with check (id = (select auth.uid()));
create policy perfil_editar on public.perfis for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

drop policy if exists clientes_dono on public.clientes;
create policy clientes_dono on public.clientes for all to authenticated
  using (vendedor_id = (select auth.uid()))
  with check (vendedor_id = (select auth.uid()));

-- atendimentos e vendas: além de serem do vendedor, o cliente ligado
-- também precisa ser dele
drop policy if exists atend_dono on public.atendimentos;
create policy atend_dono on public.atendimentos for all to authenticated
  using (vendedor_id = (select auth.uid()))
  with check (
    vendedor_id = (select auth.uid())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid()))
  );

drop policy if exists vendas_dono on public.vendas;
create policy vendas_dono on public.vendas for all to authenticated
  using (vendedor_id = (select auth.uid()))
  with check (
    vendedor_id = (select auth.uid())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid()))
  );

drop policy if exists assinatura_ler on public.assinaturas;
create policy assinatura_ler on public.assinaturas for select to authenticated
  using (vendedor_id = (select auth.uid()));
-- (sem insert/update/delete para o vendedor)

-- ---------------------------------------------------------------------
-- Permissões: só usuários logados; visitante anônimo não acessa nada
-- ---------------------------------------------------------------------
revoke all on public.perfis, public.clientes, public.atendimentos, public.vendas, public.assinaturas from anon;
grant select, insert, update          on public.perfis       to authenticated;
grant select, insert, update, delete  on public.clientes     to authenticated;
grant select, insert, update, delete  on public.atendimentos to authenticated;
grant select, insert, update, delete  on public.vendas       to authenticated;
grant select                          on public.assinaturas  to authenticated;

-- ---------------------------------------------------------------------
-- Documentos no Google Drive do vendedor (mesmo conteúdo da migração 002)
-- ---------------------------------------------------------------------
-- pasta raiz "VeloVenda" no Drive do vendedor e pasta de cada cliente
alter table public.perfis   add column if not exists drive_pasta_id text;
alter table public.clientes add column if not exists drive_pasta_id text;

create table if not exists public.arquivos (
  id           uuid primary key default gen_random_uuid(),
  vendedor_id  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  cliente_id   uuid not null references public.clientes(id) on delete cascade,
  venda_id     uuid references public.vendas(id) on delete set null,
  drive_id     text not null,
  nome         text not null,
  categoria    text,
  mime         text,
  tamanho      integer check (tamanho is null or tamanho >= 0),
  criado_em    timestamptz not null default now()
);
create index if not exists arquivos_cliente on public.arquivos (cliente_id, criado_em);

alter table public.arquivos enable row level security;

drop policy if exists arquivos_dono on public.arquivos;
create policy arquivos_dono on public.arquivos for all to authenticated
  using (vendedor_id = (select auth.uid()))
  with check (
    vendedor_id = (select auth.uid())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid()))
    and (venda_id is null or exists (select 1 from public.vendas v where v.id = venda_id and v.vendedor_id = (select auth.uid())))
  );

revoke all on public.arquivos from anon;
grant select, insert, update, delete on public.arquivos to authenticated;
