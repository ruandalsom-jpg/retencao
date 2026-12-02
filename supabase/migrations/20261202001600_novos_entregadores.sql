-- Novos entregadores vindos do cadastro: fila compartilhada, último atendente,
-- histórico completo de verificações/contatos e cruzamento com o Power BI por UUID.
begin;

create table if not exists public.novos_entregadores (
  id text primary key,
  entregador_id text not null unique,
  nome text not null default '',
  praca text not null default '',
  subpraca text,
  celular text,
  modal text,
  data_cadastro date,
  etapa text not null default 'novo'
    check (etapa in ('novo','em_contato','aguardando','ativado','encerrado')),
  aberto boolean not null default true,
  proximo_contato date,
  ultimo_atendente_id uuid references public.colaboradores(id),
  ultimo_atendente_nome text,
  ultimo_atendimento_em timestamptz,
  ultima_acao text,
  dados_origem jsonb not null default '{}'::jsonb,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  constraint novos_entregadores_etapa_abertura
    check (aberto = (etapa in ('novo','em_contato','aguardando')))
);

create index if not exists novos_entregadores_etapa_idx
  on public.novos_entregadores (etapa, data_cadastro desc nulls last, criado_em desc);
create index if not exists novos_entregadores_atendente_idx
  on public.novos_entregadores (ultimo_atendente_id, ultimo_atendimento_em desc);

create table if not exists public.novos_entregadores_historico (
  id bigint generated always as identity primary key,
  novo_entregador_id text not null references public.novos_entregadores(id) on delete cascade,
  autor_id uuid not null references public.colaboradores(id),
  autor_nome text not null,
  tipo text not null check (tipo in ('verificacao','contato','etapa')),
  canal text,
  resultado text not null,
  observacao text,
  etapa_anterior text,
  etapa_nova text,
  retorno date,
  criado_em timestamptz not null default now()
);

create index if not exists novos_entregadores_historico_driver_idx
  on public.novos_entregadores_historico (novo_entregador_id, id desc);

alter table public.novos_entregadores enable row level security;
alter table public.novos_entregadores_historico enable row level security;

drop policy if exists acesso_novos_entregadores on public.novos_entregadores;
create policy acesso_novos_entregadores on public.novos_entregadores
  for select to authenticated using (
    exists (select 1 from public.colaboradores where id = (select auth.uid()))
  );

drop policy if exists acesso_novos_entregadores_historico on public.novos_entregadores_historico;
create policy acesso_novos_entregadores_historico on public.novos_entregadores_historico
  for select to authenticated using (
    exists (select 1 from public.colaboradores where id = (select auth.uid()))
  );

revoke all on public.novos_entregadores, public.novos_entregadores_historico from anon, authenticated;
grant select on public.novos_entregadores, public.novos_entregadores_historico to authenticated;
grant select, insert, update on public.novos_entregadores to service_role;

create or replace function public.sincronizar_novos_entregadores(p_linhas jsonb)
returns integer language plpgsql security invoker set search_path = '' as $$
declare
  total integer;
begin
  if p_linhas is null or jsonb_typeof(p_linhas) <> 'array' then
    raise exception 'Lote de novos entregadores inválido';
  end if;
  if jsonb_array_length(p_linhas) not between 1 and 20000 or exists (
    select 1 from jsonb_array_elements(p_linhas) as r(dados)
    where jsonb_typeof(dados) is distinct from 'object'
       or coalesce(trim(dados->>'entregador_id'), '') = ''
       or (coalesce(trim(dados->>'data_cadastro'), '') <> ''
           and (dados->>'data_cadastro') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')
  ) then
    raise exception 'Confira os dados dos novos entregadores (UUID obrigatório e data no formato AAAA-MM-DD)';
  end if;

  perform pg_advisory_xact_lock(171147);

  with origem as (
    select distinct on (lower(trim(dados->>'entregador_id')))
      lower(trim(dados->>'entregador_id')) as entregador_id,
      coalesce(nullif(trim(dados->>'nome'), ''), '') as nome,
      coalesce(nullif(trim(dados->>'praca'), ''), '') as praca,
      nullif(trim(coalesce(dados->>'subpraca', '')), '') as subpraca,
      nullif(trim(coalesce(dados->>'celular', '')), '') as celular,
      nullif(trim(coalesce(dados->>'modal', '')), '') as modal,
      case when nullif(trim(coalesce(dados->>'data_cadastro', '')), '') is not null
        then (dados->>'data_cadastro')::date else null end as data_cadastro,
      case when jsonb_typeof(dados->'dados_origem') = 'object'
        then dados->'dados_origem' else '{}'::jsonb end as dados_origem
    from jsonb_array_elements(p_linhas) as r(dados)
  )
  insert into public.novos_entregadores (
    id, entregador_id, nome, praca, subpraca, celular, modal, data_cadastro, dados_origem
  )
  select
    'CAD-' || gen_random_uuid()::text,
    o.entregador_id,
    o.nome,
    o.praca,
    o.subpraca,
    o.celular,
    o.modal,
    o.data_cadastro,
    o.dados_origem
  from origem o
  on conflict (entregador_id) do update set
    nome = coalesce(nullif(excluded.nome, ''), novos_entregadores.nome),
    praca = coalesce(nullif(excluded.praca, ''), novos_entregadores.praca),
    subpraca = coalesce(excluded.subpraca, novos_entregadores.subpraca),
    celular = coalesce(excluded.celular, novos_entregadores.celular),
    modal = coalesce(excluded.modal, novos_entregadores.modal),
    data_cadastro = coalesce(excluded.data_cadastro, novos_entregadores.data_cadastro),
    dados_origem = coalesce(novos_entregadores.dados_origem, '{}'::jsonb)
      || (excluded.dados_origem - 'Destaque'),
    atualizado_em = now();

  get diagnostics total = row_count;
  return total;
end
$$;

create or replace function public.verificar_novo_entregador(p_id text, p_observacao text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_nome text;
  v_etapa text;
begin
  select nome into v_nome from public.colaboradores where id = auth.uid();
  if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;
  if length(coalesce(p_observacao, '')) > 1000 then
    raise exception 'Observação muito longa';
  end if;

  select etapa into v_etapa from public.novos_entregadores where id = p_id for update;
  if not found then raise exception 'Entregador não encontrado'; end if;

  update public.novos_entregadores set
    ultimo_atendente_id = auth.uid(),
    ultimo_atendente_nome = v_nome,
    ultimo_atendimento_em = now(),
    ultima_acao = 'Verificado',
    atualizado_em = now()
  where id = p_id;

  insert into public.novos_entregadores_historico (
    novo_entregador_id, autor_id, autor_nome, tipo, resultado, observacao, etapa_anterior, etapa_nova
  ) values (
    p_id, auth.uid(), v_nome, 'verificacao', 'Verificado', nullif(trim(coalesce(p_observacao, '')), ''), v_etapa, v_etapa
  );
end
$$;

create or replace function public.mover_novo_entregador(p_id text, p_etapa text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_nome text;
  v_etapa_anterior text;
  v_rotulo text;
begin
  select nome into v_nome from public.colaboradores where id = auth.uid();
  if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;
  if p_etapa is null or p_etapa not in ('novo','em_contato','aguardando') then
    raise exception 'Registre um atendimento para finalizar ou ativar o entregador';
  end if;

  select etapa into v_etapa_anterior from public.novos_entregadores where id = p_id for update;
  if not found then raise exception 'Entregador não encontrado'; end if;
  if v_etapa_anterior = p_etapa then return; end if;

  v_rotulo := case p_etapa
    when 'novo' then 'Novos cadastros'
    when 'em_contato' then 'Em contato'
    when 'aguardando' then 'Aguardando retorno'
    else p_etapa
  end;

  update public.novos_entregadores set
    etapa = p_etapa,
    aberto = true,
    ultimo_atendente_id = auth.uid(),
    ultimo_atendente_nome = v_nome,
    ultimo_atendimento_em = now(),
    ultima_acao = 'Movido para ' || v_rotulo,
    atualizado_em = now()
  where id = p_id;

  insert into public.novos_entregadores_historico (
    novo_entregador_id, autor_id, autor_nome, tipo, resultado, etapa_anterior, etapa_nova
  ) values (
    p_id, auth.uid(), v_nome, 'etapa', 'Movido para ' || v_rotulo, v_etapa_anterior, p_etapa
  );
end
$$;

create or replace function public.registrar_contato_novo_entregador(
  p_id text,
  p_canal text,
  p_resultado text,
  p_observacao text,
  p_acao text,
  p_data date,
  p_etapa text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_nome text;
  v_etapa_anterior text;
  v_aberto boolean;
  v_novo_retorno date;
begin
  select nome into v_nome from public.colaboradores where id = auth.uid();
  if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  if p_acao is null or p_acao not in ('manter','agendar','concluir')
    or p_etapa is null or p_etapa not in ('novo','em_contato','aguardando','ativado','encerrado')
    or p_canal is null or p_canal not in ('WhatsApp','Ligação','Outro')
    or nullif(trim(p_resultado), '') is null or length(p_resultado) > 100
    or length(coalesce(p_observacao, '')) > 3000
    or (p_acao = 'agendar' and (p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date))
  then
    raise exception 'Confira os dados do atendimento';
  end if;

  select etapa into v_etapa_anterior from public.novos_entregadores where id = p_id for update;
  if not found then raise exception 'Entregador não encontrado'; end if;

  v_aberto := p_etapa in ('novo','em_contato','aguardando');

  update public.novos_entregadores set
    etapa = p_etapa,
    aberto = v_aberto,
    proximo_contato = case
      when not v_aberto or p_acao = 'concluir' then null
      when p_acao = 'agendar' then p_data
      else proximo_contato
    end,
    ultimo_atendente_id = auth.uid(),
    ultimo_atendente_nome = v_nome,
    ultimo_atendimento_em = now(),
    ultima_acao = trim(p_resultado),
    atualizado_em = now()
  where id = p_id
  returning proximo_contato into v_novo_retorno;

  insert into public.novos_entregadores_historico (
    novo_entregador_id, autor_id, autor_nome, tipo, canal, resultado, observacao,
    etapa_anterior, etapa_nova, retorno
  ) values (
    p_id, auth.uid(), v_nome, 'contato', p_canal, trim(p_resultado),
    nullif(trim(coalesce(p_observacao, '')), ''), v_etapa_anterior, p_etapa, v_novo_retorno
  );
end
$$;

create or replace function public.alternar_destaque_novo_entregador(p_id text, p_destaque boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.colaboradores where id = auth.uid()) then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;
  update public.novos_entregadores
  set dados_origem = coalesce(dados_origem, '{}'::jsonb) || jsonb_build_object('Destaque', coalesce(p_destaque, false)),
      atualizado_em = now()
  where id = p_id;
  if not found then raise exception 'Entregador não encontrado'; end if;
end
$$;

create or replace function public.evolucao_novo_entregador(p_entregador_id text)
returns table (
  semana text,
  prioridade text,
  motivo text,
  horas_online text,
  pedidos text,
  ofertas text,
  rejeicao_pct text,
  semanas_inativo text
) language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.colaboradores where id = auth.uid()) then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;
  return query
  select
    i.semana,
    i.dados->'colunas'->>5 as prioridade,
    i.dados->'colunas'->>4 as motivo,
    i.dados->'colunas'->>6 as horas_online,
    i.dados->'colunas'->>10 as pedidos,
    i.dados->'colunas'->>11 as ofertas,
    i.dados->'colunas'->>16 as rejeicao_pct,
    i.dados->'colunas'->>8 as semanas_inativo
  from public.importacoes_semanais i
  where i.entregador_id = lower(trim(coalesce(p_entregador_id, '')))
  order by i.semana desc;
end
$$;

create or replace function public.status_producao_novos_entregadores(p_entregador_ids text[])
returns table (
  entregador_id text,
  ultima_semana text,
  prioridade text,
  horas_online text,
  pedidos text,
  ja_rodou boolean
) language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.colaboradores where id = auth.uid()) then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;
  if p_entregador_ids is null or cardinality(p_entregador_ids) = 0 then
    return;
  end if;
  return query
  with alvo as (
    select distinct lower(trim(x)) as eid
    from unnest(p_entregador_ids) as x
    where nullif(trim(x), '') is not null
  ),
  ultima as (
    select distinct on (i.entregador_id)
      i.entregador_id,
      i.semana as ultima_semana,
      i.dados->'colunas'->>5 as prioridade,
      i.dados->'colunas'->>6 as horas_online,
      i.dados->'colunas'->>10 as pedidos
    from public.importacoes_semanais i
    join alvo a on a.eid = i.entregador_id
    order by i.entregador_id, i.semana desc
  ),
  rodou as (
    select
      i.entregador_id,
      bool_or(
        (case when replace(coalesce(i.dados->'colunas'->>6, ''), ',', '.') ~ '^[0-9]+(\.[0-9]+)?$'
          then replace(i.dados->'colunas'->>6, ',', '.')::numeric > 0 else false end)
        or
        (case when replace(coalesce(i.dados->'colunas'->>10, ''), ',', '.') ~ '^[0-9]+(\.[0-9]+)?$'
          then replace(i.dados->'colunas'->>10, ',', '.')::numeric > 0 else false end)
      ) as ja_rodou
    from public.importacoes_semanais i
    join alvo a on a.eid = i.entregador_id
    group by i.entregador_id
  )
  select
    u.entregador_id,
    u.ultima_semana,
    u.prioridade,
    u.horas_online,
    u.pedidos,
    coalesce(r.ja_rodou, false) as ja_rodou
  from ultima u
  left join rodou r on r.entregador_id = u.entregador_id;
end
$$;

revoke all on function public.sincronizar_novos_entregadores(jsonb) from public, anon, authenticated;
grant execute on function public.sincronizar_novos_entregadores(jsonb) to service_role;

revoke all on function
  public.verificar_novo_entregador(text, text),
  public.mover_novo_entregador(text, text),
  public.registrar_contato_novo_entregador(text, text, text, text, text, date, text),
  public.alternar_destaque_novo_entregador(text, boolean),
  public.evolucao_novo_entregador(text),
  public.status_producao_novos_entregadores(text[])
from public, anon;

grant execute on function
  public.verificar_novo_entregador(text, text),
  public.mover_novo_entregador(text, text),
  public.registrar_contato_novo_entregador(text, text, text, text, text, date, text),
  public.alternar_destaque_novo_entregador(text, boolean),
  public.evolucao_novo_entregador(text),
  public.status_producao_novos_entregadores(text[])
to authenticated;

notify pgrst, 'reload schema';
commit;
