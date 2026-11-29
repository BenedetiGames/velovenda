-- =====================================================================
-- VeloVenda — migração 002: documentos no Google Drive do vendedor
-- Rodar UMA vez no projeto que já tem o schema.sql (pode repetir sem erro).
--
-- Os arquivos em si ficam no Google Drive do próprio vendedor
-- (pasta "VeloVenda" > pasta do cliente). Aqui no banco fica só a
-- referência: nome, categoria e o ID do arquivo no Drive.
-- =====================================================================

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
