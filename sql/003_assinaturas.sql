-- =====================================================================
-- VeloVenda — migração 003: assinatura, teste grátis, afiliados e painel
-- Como usar: Supabase > SQL Editor > New query > colar tudo > Run.
-- Roda por cima do schema.sql + 002 e pode rodar de novo sem estragar nada.
--
-- Regras:
--  * Convidados (beta): acesso sem prazo até o lançamento; depois, +2 anos.
--  * Quem chega sem convite: teste grátis (7 dias, ajustável em config).
--  * Pagamento aprovado estende o acesso (mensal, anual, 2 anos).
--  * Acesso vencido: o vendedor ainda VÊ e exporta os próprios dados,
--    mas não cria, altera nem apaga nada.
--  * Afiliado ganha comissao_pct (10%) de cada pagamento de quem indicou.
--  * O painel do administrador vê vendedores, assinaturas, pagamentos e
--    comissões. Clientes, atendimentos, vendas e arquivos continuam
--    visíveis só para o próprio vendedor.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Configuração geral (uma linha só)
-- ---------------------------------------------------------------------
create table if not exists public.config (
  id            boolean primary key default true check (id),
  lancamento    date,                                   -- vazio = ainda em beta
  dias_teste    integer not null default 7 check (dias_teste between 0 and 90),
  preco_mensal  numeric(10,2) not null default 22.90 check (preco_mensal > 0),
  preco_anual   numeric(10,2) not null default 199.90 check (preco_anual > 0),
  preco_2anos   numeric(10,2) not null default 349.90 check (preco_2anos > 0),
  comissao_pct  numeric(5,2)  not null default 10 check (comissao_pct between 0 and 100)
);
insert into public.config (id) values (true) on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- Administradores (quem abre o painel)
-- ---------------------------------------------------------------------
create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
insert into public.admins (user_id)
  select id from auth.users where lower(email) = 'flavio.benedeti@gmail.com'
  on conflict do nothing;

create or replace function public.eh_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins where user_id = (select auth.uid()))
$$;

-- ---------------------------------------------------------------------
-- Assinatura: novas colunas
-- status: teste | ativa | beta (convidado) | cortesia | bloqueada
-- ---------------------------------------------------------------------
alter table public.assinaturas add column if not exists convidado    boolean not null default false;
alter table public.assinaturas add column if not exists indicado_por uuid references auth.users(id) on delete set null;
alter table public.assinaturas add column if not exists criado_em    timestamptz not null default now();

do $$ begin
  if (select data_type from information_schema.columns
      where table_schema = 'public' and table_name = 'assinaturas' and column_name = 'valido_ate') = 'date' then
    alter table public.assinaturas alter column valido_ate type timestamptz using valido_ate::timestamptz;
  end if;
end $$;

alter table public.assinaturas drop constraint if exists assinaturas_status_check;
alter table public.assinaturas add constraint assinaturas_status_check
  check (status in ('teste','ativa','beta','cortesia','bloqueada','atrasada','cancelada'));
alter table public.assinaturas alter column status set default 'teste';

-- quem já estava no beta é convidado
update public.assinaturas set convidado = true where status = 'beta' and not convidado;

-- convites por e-mail: quem entrar com um desses e-mails já nasce convidado
create table if not exists public.convites (
  email     text primary key check (email = lower(trim(email)) and email like '%@%'),
  nome      text,
  criado_em timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Até quando vai o acesso de um vendedor
-- ---------------------------------------------------------------------
create or replace function public.acesso_ate(p_vendedor uuid)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select case
    when a.status in ('bloqueada','cancelada') then '-infinity'::timestamptz
    else greatest(
      coalesce(a.valido_ate, '-infinity'::timestamptz),
      case when a.convidado
           then coalesce((select (c.lancamento + interval '2 years')::timestamptz from public.config c), 'infinity'::timestamptz)
           else '-infinity'::timestamptz end)
  end
  from public.assinaturas a where a.vendedor_id = p_vendedor
$$;

create or replace function public.tem_acesso()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.acesso_ate((select auth.uid())) > now(), false)
$$;

-- ---------------------------------------------------------------------
-- Afiliados, pagamentos e comissões
-- ---------------------------------------------------------------------
create table if not exists public.afiliados (
  vendedor_id uuid primary key references auth.users(id) on delete cascade,
  codigo      text not null unique check (codigo ~ '^[A-Z0-9]{3,20}$'),
  pix         text,
  ativo       boolean not null default true,
  criado_em   timestamptz not null default now()
);

create table if not exists public.pagamentos (
  id            uuid primary key default gen_random_uuid(),
  vendedor_id   uuid not null references auth.users(id) on delete cascade,
  plano         text not null check (plano in ('mensal','anual','2anos')),
  valor         numeric(10,2) not null check (valor >= 0),
  meio          text,
  mp_payment_id text unique,
  acesso_de     timestamptz,
  acesso_ate    timestamptz,
  criado_em     timestamptz not null default now()
);
create index if not exists pagamentos_vendedor on public.pagamentos (vendedor_id, criado_em);

create table if not exists public.comissoes (
  id           uuid primary key default gen_random_uuid(),
  afiliado_id  uuid not null references auth.users(id) on delete cascade,
  pagamento_id uuid not null unique references public.pagamentos(id) on delete cascade,
  indicado_id  uuid references auth.users(id) on delete set null,
  valor        numeric(10,2) not null check (valor >= 0),
  status       text not null default 'a_pagar' check (status in ('a_pagar','paga','cancelada')),
  paga_em      timestamptz,
  criado_em    timestamptz not null default now()
);
create index if not exists comissoes_afiliado on public.comissoes (afiliado_id, status);

-- cria o código de afiliado a partir do primeiro nome (BRUNO, BRUNO2…)
create or replace function public.criar_afiliado(p_vendedor uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare v_base text; v_cod text; n int := 1;
begin
  select codigo into v_cod from public.afiliados where vendedor_id = p_vendedor;
  if v_cod is not null then return v_cod; end if;
  select upper(regexp_replace(translate(split_part(coalesce(nullif(trim(p.nome), ''), 'VENDEDOR'), ' ', 1),
           'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC'), '[^A-Za-z0-9]', '', 'g'))
    into v_base from public.perfis p where p.id = p_vendedor;
  v_base := left(coalesce(nullif(v_base, ''), 'VENDEDOR'), 16);
  if length(v_base) < 3 then v_base := rpad(v_base, 3, 'X'); end if;
  v_cod := v_base;
  while exists (select 1 from public.afiliados where codigo = v_cod) loop
    n := n + 1; v_cod := v_base || n;
  end loop;
  insert into public.afiliados (vendedor_id, codigo) values (p_vendedor, v_cod);
  return v_cod;
end $$;

-- convidados atuais viram afiliados
do $$ declare r record; begin
  for r in select vendedor_id from public.assinaturas where convidado loop
    perform public.criar_afiliado(r.vendedor_id);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- Novo usuário: perfil + assinatura (convidado se o e-mail estiver em
-- convites; senão, teste grátis)
-- ---------------------------------------------------------------------
create or replace function public.novo_usuario()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_conv boolean; v_dias int;
begin
  insert into public.perfis (id, nome)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email, '@', 1)))
  on conflict (id) do nothing;

  v_conv := exists (select 1 from public.convites where email = lower(trim(new.email)));
  select dias_teste into v_dias from public.config;

  insert into public.assinaturas (vendedor_id, status, convidado, valido_ate)
  values (new.id,
          case when v_conv then 'beta' else 'teste' end,
          v_conv,
          case when v_conv then null else now() + make_interval(days => coalesce(v_dias, 7)) end)
  on conflict (vendedor_id) do nothing;

  if v_conv then perform public.criar_afiliado(new.id); end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- Pagamento aprovado: estende o acesso e lança a comissão do afiliado.
-- Só quem chama é a função do Mercado Pago (chave de serviço) ou o
-- painel do administrador. Repetir o mesmo pagamento não duplica nada.
-- ---------------------------------------------------------------------
create or replace function public.processar_pagamento(
  p_vendedor uuid, p_plano text, p_valor numeric, p_meio text, p_mp_id text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_per interval; v_ini timestamptz; v_fim timestamptz; v_pag uuid; v_afil uuid; v_pct numeric; v_atual timestamptz;
begin
  if p_mp_id is not null then
    select id into v_pag from public.pagamentos where mp_payment_id = p_mp_id;
    if v_pag is not null then return v_pag; end if;
  end if;
  v_per := case p_plano when 'mensal' then interval '1 month' when 'anual' then interval '1 year'
                        when '2anos' then interval '2 years' end;
  if v_per is null then raise exception 'plano inválido: %', p_plano; end if;

  perform 1 from public.assinaturas where vendedor_id = p_vendedor for update;
  if not found then raise exception 'vendedor sem assinatura'; end if;

  v_atual := public.acesso_ate(p_vendedor);
  v_ini := case when v_atual is null or v_atual < now() or v_atual = 'infinity' then now() else v_atual end;
  v_fim := v_ini + v_per;

  insert into public.pagamentos (vendedor_id, plano, valor, meio, mp_payment_id, acesso_de, acesso_ate)
  values (p_vendedor, p_plano, p_valor, p_meio, p_mp_id, v_ini, v_fim)
  returning id into v_pag;

  update public.assinaturas
     set valido_ate = greatest(coalesce(valido_ate, '-infinity'::timestamptz), v_fim),
         plano = p_plano,
         status = case when status in ('beta','cortesia') then status else 'ativa' end,
         atualizado_em = now()
   where vendedor_id = p_vendedor;

  select a.indicado_por into v_afil from public.assinaturas a where a.vendedor_id = p_vendedor;
  if v_afil is not null and exists (select 1 from public.afiliados f where f.vendedor_id = v_afil and f.ativo) then
    select comissao_pct into v_pct from public.config;
    insert into public.comissoes (afiliado_id, pagamento_id, indicado_id, valor)
    values (v_afil, v_pag, p_vendedor, round(p_valor * coalesce(v_pct, 10) / 100, 2));
  end if;
  return v_pag;
end $$;

-- ---------------------------------------------------------------------
-- Para o app do vendedor
-- ---------------------------------------------------------------------
-- situação da assinatura, preços e dados de afiliado numa chamada só
create or replace function public.minha_assinatura()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'status', a.status, 'convidado', a.convidado, 'plano', a.plano,
    'valido_ate', a.valido_ate, 'acesso_ate', public.acesso_ate(a.vendedor_id),
    'tem_acesso', coalesce(public.acesso_ate(a.vendedor_id) > now(), false),
    'indicado', a.indicado_por is not null,
    'lancamento', c.lancamento, 'dias_teste', c.dias_teste, 'comissao_pct', c.comissao_pct,
    'precos', jsonb_build_object('mensal', c.preco_mensal, 'anual', c.preco_anual, '2anos', c.preco_2anos),
    'afiliado', (select jsonb_build_object('codigo', f.codigo, 'pix', f.pix, 'ativo', f.ativo)
                   from public.afiliados f where f.vendedor_id = a.vendedor_id))
  from public.assinaturas a cross join public.config c
  where a.vendedor_id = (select auth.uid())
$$;

-- quem entrou por um link de indicação (?ref=CODIGO) registra o afiliado
create or replace function public.registrar_indicacao(p_codigo text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_afil uuid;
begin
  select vendedor_id into v_afil from public.afiliados
   where codigo = upper(trim(p_codigo)) and ativo and vendedor_id <> (select auth.uid());
  if v_afil is null then return false; end if;
  update public.assinaturas set indicado_por = v_afil
   where vendedor_id = (select auth.uid()) and indicado_por is null and not convidado
     and criado_em > now() - interval '30 days';
  return found;
end $$;

-- o afiliado vê quem indicou (só o primeiro nome) e o que ganhou
create or replace function public.minhas_indicacoes()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'indicados', coalesce((
      select jsonb_agg(jsonb_build_object(
        'nome', split_part(coalesce(p.nome, 'Vendedor'), ' ', 1),
        'desde', a.criado_em,
        'situacao', case when a.status = 'teste' then 'teste'
                         when public.acesso_ate(a.vendedor_id) > now() then 'assinante'
                         else 'vencido' end) order by a.criado_em desc)
      from public.assinaturas a left join public.perfis p on p.id = a.vendedor_id
      where a.indicado_por = (select auth.uid())), '[]'::jsonb),
    'a_receber', coalesce((select sum(valor) from public.comissoes where afiliado_id = (select auth.uid()) and status = 'a_pagar'), 0),
    'recebido',  coalesce((select sum(valor) from public.comissoes where afiliado_id = (select auth.uid()) and status = 'paga'), 0)
  )
$$;

-- o afiliado informa a chave Pix para receber
create or replace function public.salvar_pix(p_pix text)
returns void language sql security definer set search_path = '' as $$
  update public.afiliados set pix = nullif(left(trim(p_pix), 120), '') where vendedor_id = (select auth.uid())
$$;

-- ---------------------------------------------------------------------
-- Painel do administrador (todas conferem eh_admin())
-- ---------------------------------------------------------------------
create or replace function public.admin_vendedores()
returns table (id uuid, email text, nome text, loja text, telefone text, status text, convidado boolean,
               plano text, valido_ate timestamptz, acesso_ate timestamptz, indicado_por_nome text,
               codigo text, criado_em timestamptz, ultimo_login timestamptz, pago_total numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  return query
    select u.id, u.email::text, p.nome, p.loja, p.telefone, a.status, a.convidado, a.plano, a.valido_ate,
           public.acesso_ate(u.id), ip.nome, f.codigo, a.criado_em, u.last_sign_in_at,
           coalesce((select sum(g.valor) from public.pagamentos g where g.vendedor_id = u.id), 0)
      from auth.users u
      left join public.perfis p on p.id = u.id
      left join public.assinaturas a on a.vendedor_id = u.id
      left join public.perfis ip on ip.id = a.indicado_por
      left join public.afiliados f on f.vendedor_id = u.id
     order by a.criado_em desc nulls last;
end $$;

create or replace function public.admin_definir(p_vendedor uuid, p_status text, p_convidado boolean, p_valido_ate timestamptz)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  update public.assinaturas
     set status = p_status, convidado = p_convidado, valido_ate = p_valido_ate, atualizado_em = now()
   where vendedor_id = p_vendedor;
  if p_convidado then perform public.criar_afiliado(p_vendedor); end if;
end $$;

create or replace function public.admin_config(p jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  update public.config set
    lancamento   = case when p ? 'lancamento' then nullif(p->>'lancamento', '')::date else lancamento end,
    dias_teste   = coalesce((p->>'dias_teste')::int, dias_teste),
    preco_mensal = coalesce((p->>'preco_mensal')::numeric, preco_mensal),
    preco_anual  = coalesce((p->>'preco_anual')::numeric, preco_anual),
    preco_2anos  = coalesce((p->>'preco_2anos')::numeric, preco_2anos),
    comissao_pct = coalesce((p->>'comissao_pct')::numeric, comissao_pct);
end $$;

create or replace function public.admin_convites()
returns setof public.convites language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  return query select * from public.convites order by criado_em;
end $$;

create or replace function public.admin_convidar(p_email text, p_nome text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid uuid;
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  insert into public.convites (email, nome) values (lower(trim(p_email)), nullif(trim(p_nome), ''))
  on conflict (email) do update set nome = coalesce(excluded.nome, public.convites.nome);
  -- se a pessoa já tem conta, vira convidada na hora
  select id into v_uid from auth.users where lower(email) = lower(trim(p_email));
  if v_uid is not null then
    update public.assinaturas set convidado = true, status = 'beta', atualizado_em = now() where vendedor_id = v_uid;
    perform public.criar_afiliado(v_uid);
  end if;
end $$;

create or replace function public.admin_desconvidar(p_email text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  delete from public.convites where email = lower(trim(p_email));
end $$;

create or replace function public.admin_pagamento_manual(p_vendedor uuid, p_plano text, p_valor numeric)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  return public.processar_pagamento(p_vendedor, p_plano, p_valor, 'manual', null);
end $$;

create or replace function public.admin_pagamentos()
returns table (id uuid, vendedor text, plano text, valor numeric, meio text, criado_em timestamptz, acesso_ate timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  return query
    select g.id, coalesce(p.nome, u.email::text), g.plano, g.valor, g.meio, g.criado_em, g.acesso_ate
      from public.pagamentos g
      left join public.perfis p on p.id = g.vendedor_id
      left join auth.users u on u.id = g.vendedor_id
     order by g.criado_em desc limit 500;
end $$;

create or replace function public.admin_comissoes()
returns table (afiliado_id uuid, nome text, codigo text, pix text, a_pagar numeric, pago numeric, indicados bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  return query
    select f.vendedor_id, p.nome, f.codigo, f.pix,
           coalesce((select sum(c.valor) from public.comissoes c where c.afiliado_id = f.vendedor_id and c.status = 'a_pagar'), 0),
           coalesce((select sum(c.valor) from public.comissoes c where c.afiliado_id = f.vendedor_id and c.status = 'paga'), 0),
           (select count(*) from public.assinaturas a where a.indicado_por = f.vendedor_id)
      from public.afiliados f left join public.perfis p on p.id = f.vendedor_id
     order by 5 desc, p.nome;
end $$;

create or replace function public.admin_pagar_comissoes(p_afiliado uuid)
returns numeric language plpgsql security definer set search_path = '' as $$
declare v_total numeric;
begin
  if not public.eh_admin() then raise exception 'acesso negado'; end if;
  with u as (
    update public.comissoes set status = 'paga', paga_em = now()
     where afiliado_id = p_afiliado and status = 'a_pagar'
    returning valor)
  select coalesce(sum(valor), 0) into v_total from u;
  return v_total;
end $$;

-- ---------------------------------------------------------------------
-- Regras de acesso das tabelas de dados: ler sempre (o que é seu);
-- criar, alterar e apagar só com acesso em dia.
-- ---------------------------------------------------------------------
drop policy if exists clientes_dono   on public.clientes;
drop policy if exists clientes_ler    on public.clientes;
drop policy if exists clientes_criar  on public.clientes;
drop policy if exists clientes_editar on public.clientes;
drop policy if exists clientes_apagar on public.clientes;
create policy clientes_ler    on public.clientes for select to authenticated using (vendedor_id = (select auth.uid()));
create policy clientes_criar  on public.clientes for insert to authenticated
  with check (vendedor_id = (select auth.uid()) and (select public.tem_acesso()));
create policy clientes_editar on public.clientes for update to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()))
  with check (vendedor_id = (select auth.uid()));
create policy clientes_apagar on public.clientes for delete to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()));

drop policy if exists atend_dono   on public.atendimentos;
drop policy if exists atend_ler    on public.atendimentos;
drop policy if exists atend_criar  on public.atendimentos;
drop policy if exists atend_editar on public.atendimentos;
drop policy if exists atend_apagar on public.atendimentos;
create policy atend_ler    on public.atendimentos for select to authenticated using (vendedor_id = (select auth.uid()));
create policy atend_criar  on public.atendimentos for insert to authenticated
  with check (vendedor_id = (select auth.uid()) and (select public.tem_acesso())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid())));
create policy atend_editar on public.atendimentos for update to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()))
  with check (vendedor_id = (select auth.uid())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid())));
create policy atend_apagar on public.atendimentos for delete to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()));

drop policy if exists vendas_dono   on public.vendas;
drop policy if exists vendas_ler    on public.vendas;
drop policy if exists vendas_criar  on public.vendas;
drop policy if exists vendas_editar on public.vendas;
drop policy if exists vendas_apagar on public.vendas;
create policy vendas_ler    on public.vendas for select to authenticated using (vendedor_id = (select auth.uid()));
create policy vendas_criar  on public.vendas for insert to authenticated
  with check (vendedor_id = (select auth.uid()) and (select public.tem_acesso())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid())));
create policy vendas_editar on public.vendas for update to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()))
  with check (vendedor_id = (select auth.uid())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid())));
create policy vendas_apagar on public.vendas for delete to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()));

drop policy if exists arquivos_dono   on public.arquivos;
drop policy if exists arquivos_ler    on public.arquivos;
drop policy if exists arquivos_criar  on public.arquivos;
drop policy if exists arquivos_editar on public.arquivos;
drop policy if exists arquivos_apagar on public.arquivos;
create policy arquivos_ler    on public.arquivos for select to authenticated using (vendedor_id = (select auth.uid()));
create policy arquivos_criar  on public.arquivos for insert to authenticated
  with check (vendedor_id = (select auth.uid()) and (select public.tem_acesso())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid()))
    and (venda_id is null or exists (select 1 from public.vendas v where v.id = venda_id and v.vendedor_id = (select auth.uid()))));
create policy arquivos_editar on public.arquivos for update to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()))
  with check (vendedor_id = (select auth.uid())
    and exists (select 1 from public.clientes c where c.id = cliente_id and c.vendedor_id = (select auth.uid()))
    and (venda_id is null or exists (select 1 from public.vendas v where v.id = venda_id and v.vendedor_id = (select auth.uid()))));
create policy arquivos_apagar on public.arquivos for delete to authenticated
  using (vendedor_id = (select auth.uid()) and (select public.tem_acesso()));

-- tabelas novas: RLS ligado; leitura só do que é seu, escrita só pelas funções
alter table public.config     enable row level security;
alter table public.admins     enable row level security;
alter table public.convites   enable row level security;
alter table public.afiliados  enable row level security;
alter table public.pagamentos enable row level security;
alter table public.comissoes  enable row level security;

drop policy if exists config_ler on public.config;
create policy config_ler on public.config for select to authenticated using (true);
drop policy if exists afiliado_ler on public.afiliados;
create policy afiliado_ler on public.afiliados for select to authenticated using (vendedor_id = (select auth.uid()));
drop policy if exists pagamento_ler on public.pagamentos;
create policy pagamento_ler on public.pagamentos for select to authenticated using (vendedor_id = (select auth.uid()));
drop policy if exists comissao_ler on public.comissoes;
create policy comissao_ler on public.comissoes for select to authenticated using (afiliado_id = (select auth.uid()));

revoke all on public.config, public.admins, public.convites, public.afiliados, public.pagamentos, public.comissoes from anon, authenticated;
grant select on public.config, public.afiliados, public.pagamentos, public.comissoes to authenticated;

-- ---------------------------------------------------------------------
-- Quem pode chamar cada função
-- ---------------------------------------------------------------------
revoke execute on function public.eh_admin(), public.acesso_ate(uuid), public.tem_acesso(), public.criar_afiliado(uuid),
  public.processar_pagamento(uuid, text, numeric, text, text), public.minha_assinatura(), public.registrar_indicacao(text),
  public.minhas_indicacoes(), public.salvar_pix(text), public.admin_vendedores(),
  public.admin_definir(uuid, text, boolean, timestamptz), public.admin_config(jsonb), public.admin_convites(),
  public.admin_convidar(text, text), public.admin_desconvidar(text), public.admin_pagamento_manual(uuid, text, numeric),
  public.admin_pagamentos(), public.admin_comissoes(), public.admin_pagar_comissoes(uuid)
  from public, anon;

grant execute on function public.eh_admin(), public.tem_acesso(), public.minha_assinatura(), public.registrar_indicacao(text),
  public.minhas_indicacoes(), public.salvar_pix(text), public.admin_vendedores(),
  public.admin_definir(uuid, text, boolean, timestamptz), public.admin_config(jsonb), public.admin_convites(),
  public.admin_convidar(text, text), public.admin_desconvidar(text), public.admin_pagamento_manual(uuid, text, numeric),
  public.admin_pagamentos(), public.admin_comissoes(), public.admin_pagar_comissoes(uuid)
  to authenticated;

revoke execute on function public.processar_pagamento(uuid, text, numeric, text, text), public.criar_afiliado(uuid),
  public.acesso_ate(uuid) from authenticated;
grant execute on function public.processar_pagamento(uuid, text, numeric, text, text) to service_role;
-- a função pagamento-criar lê os preços com a chave secreta (neste projeto o service_role não tem SELECT por padrão)
grant select on public.config to service_role;
