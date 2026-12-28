-- Fase 1: Padronização do ciclo de vida de casos, log auditável (eventos_caso),
-- saída automática em 1 semana fechada de Monitoramento puro (Decisão 1A),
-- quarentena contra ping-pong em Reativação (Decisão 2A),
-- limbo sem responsável na reabertura + bloqueio de Semana Parcial,
-- fix de pegar_caso_aberto, RPC meu_log_de_casos(),
-- crédito por contato efetivo no ciclo (Decisão 3A) e métricas sem somatória inflada.
begin;

-- ============================================================================
-- 1. Schema aditivo em public.casos + tabela append-only public.eventos_caso
-- ============================================================================
alter table public.casos
  add column if not exists ultimo_desfecho text,
  add column if not exists reabertura_bloqueada_ate date,
  add column if not exists fechado_em timestamptz,
  add column if not exists fechado_por uuid references public.colaboradores(id);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'casos_ultimo_desfecho_check'
      and conrelid = 'public.casos'::regclass
  ) then
    alter table public.casos
      add constraint casos_ultimo_desfecho_check
      check (ultimo_desfecho is null or ultimo_desfecho in (
        'recuperado_humano', 'encerrado_manual', 'saiu_monitoramento', 'saiu_base'
      ));
  end if;
end
$$;

create table if not exists public.eventos_caso (
  id bigserial primary key,
  caso_id text not null references public.casos(id) on delete cascade,
  tipo text not null check (tipo in (
    'fechado_manual', 'recuperado_manual', 'saiu_monitoramento', 'saiu_base',
    'reaberto_risco', 'reaberto_manual', 'movido_etapa', 'atribuido', 'devolvido_limbo'
  )),
  etapa_anterior text,
  etapa_nova text,
  responsavel_anterior_id uuid references public.colaboradores(id),
  autor_id uuid references public.colaboradores(id),
  semana_ref text,
  motivo text,
  detalhe jsonb not null default '{}'::jsonb,
  criado_em timestamptz not null default now()
);

create index if not exists eventos_caso_caso_idx
  on public.eventos_caso (caso_id, criado_em desc, id desc);
create index if not exists eventos_caso_resp_ant_idx
  on public.eventos_caso (responsavel_anterior_id, criado_em desc)
  where responsavel_anterior_id is not null;
create index if not exists eventos_caso_autor_idx
  on public.eventos_caso (autor_id, criado_em desc)
  where autor_id is not null;
create unique index if not exists eventos_caso_auto_unico_idx
  on public.eventos_caso (caso_id, tipo, semana_ref)
  where tipo in ('saiu_monitoramento', 'saiu_base', 'reaberto_risco') and semana_ref is not null;

alter table public.eventos_caso enable row level security;
revoke all on public.eventos_caso from public, anon, authenticated;
grant select on public.eventos_caso to authenticated;
grant select, insert on public.eventos_caso to service_role;

drop policy if exists acesso_eventos_caso on public.eventos_caso;
create policy acesso_eventos_caso on public.eventos_caso
  for select to authenticated using (
    (select public.e_supervisor())
    or autor_id = (select auth.uid())
    or responsavel_anterior_id = (select auth.uid())
    or exists (select 1 from public.casos c where c.id = caso_id)
  );

-- Índices adicionais para consulta de Log e crédito de contatos
create index if not exists casos_aberto_fechado_em_idx
  on public.casos (aberto, fechado_em desc nulls last, id);
create index if not exists contatos_caso_criado_idx
  on public.contatos (caso_id, criado_em desc);

-- ============================================================================
-- 2. Helpers puros
-- ============================================================================
create or replace function public.semana_iso_atual()
returns text language sql stable set search_path = '' as $$
  select to_char((now() at time zone 'America/Sao_Paulo')::date, 'IYYY-"W"IW');
$$;

create or replace function public.norm_texto(p_texto text)
returns text language sql immutable set search_path = '' as $$
  select translate(lower(trim(coalesce(p_texto, ''))), 'áàãâéêíóôõúç', 'aaaaeeiooouc');
$$;

create or replace function public.num_ptbr(p_texto text)
returns numeric language sql immutable set search_path = '' as $$
  select case
    when nullif(trim(coalesce(p_texto, '')), '') is null then 0::numeric
    when (
      case when position(',' in p_texto) > 0
        then replace(replace(trim(p_texto), '.', ''), ',', '.')
        else trim(p_texto)
      end
    ) ~ '^[0-9]+(\.[0-9]+)?$'
    then (
      case when position(',' in p_texto) > 0
        then replace(replace(trim(p_texto), '.', ''), ',', '.')
        else trim(p_texto)
      end
    )::numeric
    else 0::numeric
  end;
$$;

create or replace function public.teve_producao_efetiva(p_horas text, p_pedidos text)
returns boolean language sql immutable set search_path = '' as $$
  select public.num_ptbr(p_horas) >= (1.0 / 60.0) or public.num_ptbr(p_pedidos) >= 1;
$$;

create or replace function public.inicio_semana_iso(p_semana text)
returns date language sql immutable set search_path = '' as $$
  select case
    when p_semana ~ '^[0-9]{4}-W(0[1-9]|[1-4][0-9]|5[0-3])$' then
      date_trunc('week', make_date(left(p_semana, 4)::int, 1, 4))::date
      + ((right(p_semana, 2)::int - 1) * 7)
    else null
  end;
$$;

revoke all on function
  public.semana_iso_atual(),
  public.norm_texto(text),
  public.num_ptbr(text),
  public.teve_producao_efetiva(text, text),
  public.inicio_semana_iso(text)
from public, anon;

grant execute on function
  public.semana_iso_atual(),
  public.norm_texto(text),
  public.num_ptbr(text),
  public.teve_producao_efetiva(text, text),
  public.inicio_semana_iso(text)
to authenticated, service_role;

-- ============================================================================
-- 3. Trigger evolucao_notificar(): não notifica semana parcial, retroativa,
--    Monitoramento puro ou colaborador inativo
-- ============================================================================
create or replace function public.evolucao_notificar()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_dono uuid;
  v_aviso uuid;
  v_sem_atual text;
  v_max_fechada text;
begin
  if TG_OP = 'UPDATE'
     and NEW.prioridade is not distinct from OLD.prioridade
     and NEW.indicadores is not distinct from OLD.indicadores then
    return NEW;
  end if;

  v_sem_atual := public.semana_iso_atual();
  if NEW.semana >= v_sem_atual then
    -- Semana parcial fica gravada apenas em evolucao_semanal (não altera estado fechado nem notifica)
    return NEW;
  end if;

  update public.casos
  set ultima_semana = NEW.semana,
      prioridade_atual = NEW.prioridade
  where id = NEW.caso_id
    and coalesce(ultima_semana, semana_entrada) <= NEW.semana;

  -- Não dispara aviso para semanas retroativas antigas nem para saída automática de Monitoramento
  select max(semana) into v_max_fechada
  from public.evolucao_semanal
  where semana < v_sem_atual;

  if v_max_fechada is not null and NEW.semana < v_max_fechada then
    return NEW;
  end if;

  if public.norm_texto(NEW.prioridade) = 'monitoramento'
     and public.norm_texto(NEW.indicadores->>'motivo') = 'monitoramento' then
    return NEW;
  end if;

  select c.responsavel_id into v_dono
  from public.casos c
  join public.colaboradores col on col.id = c.responsavel_id and col.ativo
  where c.id = NEW.caso_id and c.aberto;

  if v_dono is not null then
    insert into public.novidades(destinatario_id, tipo, semana)
    values (v_dono, 'semana', NEW.semana)
    on conflict (destinatario_id, semana) do update
      set atualizado_em = clock_timestamp(),
          lida_em = null,
          removida_em = null
    returning id into v_aviso;
    insert into public.novidade_itens values (v_aviso, NEW.caso_id) on conflict do nothing;
  end if;

  return NEW;
end
$$;

revoke all on function public.evolucao_notificar() from public, anon, authenticated;

-- ============================================================================
-- 4. sincronizar_semana(): trava Parcial, reabre no limbo com quarentena (2A),
--    fecha Monitoramento puro após 1 sem. fechada (1A), arquiva zumbis (>= 2 sem.),
--    corrige motivo em semana retroativa e grava log completo em eventos_caso
-- ============================================================================
create or replace function public.sincronizar_semana(p_semana text, p_linhas jsonb)
returns integer language plpgsql security invoker set search_path = '' as $$
declare
  total integer;
  v_semana_atual text;
  v_e_parcial boolean;
  v_max_fechada text;
  v_eh_fechada_mais_recente boolean;
  v_sem_ant_fechada text;
  v_hoje date;
begin
  if p_semana is null or p_semana !~ '^[0-9]{4}-W(0[1-9]|[1-4][0-9]|5[0-3])$'
     or jsonb_typeof(p_linhas) is distinct from 'array' then
    raise exception 'Semana ou lote inválido';
  end if;
  if jsonb_array_length(p_linhas) not between 1 and 20000 or exists (
    select 1 from jsonb_array_elements(p_linhas) as r(dados)
    where (dados->>'semana') is distinct from p_semana
      or coalesce(trim(dados->>'entregador_id'), '') = ''
      or coalesce(trim(dados->>'praca'), '') = ''
      or jsonb_typeof(dados->'colunas') is distinct from 'array'
      or public.norm_texto(dados->'colunas'->>5) not in ('alta', 'media', 'reativacao', 'monitoramento')
  ) then
    raise exception 'Confira os dados da semana';
  end if;

  perform pg_advisory_xact_lock(171146);

  v_hoje := (now() at time zone 'America/Sao_Paulo')::date;
  v_semana_atual := public.semana_iso_atual();
  v_e_parcial := (p_semana >= v_semana_atual) or exists (
    select 1 from jsonb_array_elements(p_linhas) as r(dados)
    where public.norm_texto(dados->>'status_semana') = 'parcial'
  );

  select max(semana) into v_max_fechada
  from public.importacoes_semanais
  where semana < v_semana_atual;

  v_eh_fechada_mais_recente := (not v_e_parcial) and (v_max_fechada is null or p_semana >= v_max_fechada);

  with origem as (
    select lower(trim(dados->>'entregador_id')) as entregador_id, dados
    from jsonb_array_elements(p_linhas) as r(dados)
  )
  insert into public.importacoes_semanais(semana, entregador_id, dados)
  select p_semana, entregador_id, dados from origem
  on conflict (semana, entregador_id) do update
    set dados = excluded.dados, sincronizado_em = now()
    where importacoes_semanais.dados is distinct from excluded.dados;
  get diagnostics total = row_count;

  -- 4.1 Reabertura para o limbo (apenas em semana fechada mais recente, respeitando quarentena 2A)
  if v_eh_fechada_mais_recente then
    with candidatos as (
      select
        c.id,
        c.etapa as etapa_ant,
        c.responsavel_id as resp_ant,
        c.ultimo_desfecho as desfecho_ant,
        c.reabertura_bloqueada_ate,
        coalesce(i.dados->'colunas'->>4, c.motivo) as novo_motivo,
        coalesce(nullif(i.dados->>'praca', ''), c.praca) as nova_praca,
        i.dados->'colunas'->>5 as nova_prioridade,
        regexp_replace(coalesce(c.dados_origem->>'Celular', ''), '[^0-9]', '', 'g') as tel_ant,
        regexp_replace(coalesce(i.dados->'colunas'->>9, ''), '[^0-9]', '', 'g') as tel_novo,
        (
          select public.norm_texto(ev.motivo)
          from public.eventos_caso ev
          where ev.caso_id = c.id and ev.tipo = 'fechado_manual'
          order by ev.criado_em desc, ev.id desc
          limit 1
        ) as ultimo_motivo_fecho
      from public.casos c
      join public.importacoes_semanais i
        on i.semana = p_semana and i.entregador_id = c.entregador_id
      where not c.aberto
        and public.norm_texto(i.dados->'colunas'->>5) <> 'monitoramento'
        and p_semana > coalesce(c.ultima_semana, c.semana_entrada)
    ),
    elegiveis as (
      select * from candidatos
      where reabertura_bloqueada_ate is null
        or v_hoje > reabertura_bloqueada_ate
        or (
          desfecho_ant = 'encerrado_manual'
          and ultimo_motivo_fecho = 'numero invalido'
          and tel_novo <> ''
          and tel_novo <> tel_ant
        )
    ),
    reabertos as (
      update public.casos c set
        etapa = 'novo',
        aberto = true,
        responsavel_id = null,
        atribuido_em = null,
        visto_em = null,
        proximo_contato = null,
        ultimo_desfecho = null,
        reabertura_bloqueada_ate = null,
        fechado_em = null,
        fechado_por = null,
        motivo = e.novo_motivo,
        praca = e.nova_praca,
        prioridade_atual = e.nova_prioridade,
        ultima_semana = p_semana
      from elegiveis e
      where c.id = e.id
      returning c.id, e.etapa_ant, e.resp_ant, e.novo_motivo, e.nova_prioridade, e.desfecho_ant
    )
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, semana_ref, motivo, detalhe
    )
    select
      id, 'reaberto_risco', etapa_ant, 'novo', resp_ant,
      null, p_semana, novo_motivo,
      jsonb_strip_nulls(jsonb_build_object('prioridade', nova_prioridade, 'desfecho_anterior', desfecho_ant))
    from reabertos
    on conflict do nothing;
  end if;

  -- 4.2 Se subir semana retroativa mais antiga de risco, recua semana_entrada E motivo
  update public.casos c set
    semana_entrada = p_semana,
    prioridade = i.dados->'colunas'->>5,
    motivo = coalesce(nullif(trim(i.dados->'colunas'->>4), ''), c.motivo)
  from public.importacoes_semanais i
  where i.semana = p_semana
    and c.entregador_id = i.entregador_id
    and public.norm_texto(i.dados->'colunas'->>5) <> 'monitoramento'
    and p_semana < c.semana_entrada;

  -- 4.3 Cria caso novo apenas em semana fechada (evita ruído de semana parcial)
  if not v_e_parcial then
    insert into public.casos(id, entregador_id, semana_entrada, praca, motivo, prioridade, dados_origem)
    select 'RET-' || gen_random_uuid()::text, i.entregador_id, p_semana,
      i.dados->>'praca', coalesce(i.dados->'colunas'->>4, ''), i.dados->'colunas'->>5,
      jsonb_strip_nulls(jsonb_build_object(
        'NomeDriver', nullif(trim(coalesce(i.dados->>'nome_entregador', '')), ''),
        'Subpraça Principal', nullif(trim(coalesce(i.dados->'colunas'->>3, '')), ''),
        'Celular', nullif(trim(coalesce(i.dados->'colunas'->>9, '')), '')
      ))
    from public.importacoes_semanais i
    where i.semana = p_semana
      and public.norm_texto(i.dados->'colunas'->>5) <> 'monitoramento'
      and not exists (
        select 1 from public.casos c where c.entregador_id = i.entregador_id
      )
    on conflict do nothing;
  end if;

  -- 4.4 Atualiza dados de origem (NomeDriver, Subpraça Principal, Celular)
  update public.casos c
  set dados_origem = coalesce(c.dados_origem, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
    'NomeDriver', nullif(trim(coalesce(i.dados->>'nome_entregador', '')), ''),
    'Subpraça Principal', nullif(trim(coalesce(i.dados->'colunas'->>3, '')), ''),
    'Celular', nullif(trim(coalesce(i.dados->'colunas'->>9, '')), '')
  ))
  from public.importacoes_semanais i
  where i.semana = p_semana and c.entregador_id = i.entregador_id
    and (
      nullif(trim(coalesce(i.dados->>'nome_entregador', '')), '') is not null
      or nullif(trim(coalesce(i.dados->'colunas'->>9, '')), '') is not null
      or c.dados_origem is null
    );

  -- 4.5 Grava evolucao_semanal (retroativas e parciais ficam registradas para histórico/gráficos)
  insert into public.evolucao_semanal(caso_id, semana, prioridade, indicadores)
  select c.id, p_semana, i.dados->'colunas'->>5,
    jsonb_build_object(
      'motivo', i.dados->'colunas'->>4,
      'horas_online', i.dados->'colunas'->>6,
      'semanas_inativo', i.dados->'colunas'->>8,
      'pedidos', i.dados->'colunas'->>10,
      'ofertas', i.dados->'colunas'->>11,
      'rejeicao_pct', i.dados->'colunas'->>16
    )
  from public.importacoes_semanais i
  join public.casos c on c.entregador_id = i.entregador_id
  where i.semana = p_semana
  on conflict (caso_id, semana) do update
    set prioridade = excluded.prioridade, indicadores = excluded.indicadores;

  -- 4.6 Pós-processamento exclusivo da semana fechada mais recente
  if v_eh_fechada_mais_recente then
    -- (a) Saída automática após 1 semana fechada em Monitoramento puro (Decisão 1A)
    with alvos_mon as (
      select c.id, c.etapa as etapa_ant, c.responsavel_id as resp_ant
      from public.casos c
      join public.importacoes_semanais i
        on i.semana = p_semana and i.entregador_id = c.entregador_id
      where c.aberto
        and coalesce(c.ultima_semana, c.semana_entrada) = p_semana
        and public.norm_texto(i.dados->'colunas'->>5) = 'monitoramento'
        and public.norm_texto(i.dados->'colunas'->>4) = 'monitoramento'
        and public.teve_producao_efetiva(i.dados->'colunas'->>6, i.dados->'colunas'->>10)
    ),
    fechados_mon as (
      update public.casos c set
        aberto = false,
        etapa = 'encerrado',
        ultimo_desfecho = 'saiu_monitoramento',
        responsavel_id = null,
        atribuido_em = null,
        visto_em = null,
        proximo_contato = null,
        reabertura_bloqueada_ate = null,
        fechado_em = now(),
        fechado_por = null
      from alvos_mon a
      where c.id = a.id
      returning c.id, a.etapa_ant, a.resp_ant
    )
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, semana_ref, motivo
    )
    select id, 'saiu_monitoramento', etapa_ant, 'encerrado', resp_ant,
      null, p_semana, '1 semana fechada em Monitoramento puro'
    from fechados_mon
    on conflict do nothing;

    -- (b) Arquivamento de zumbis ausentes nas 2 últimas semanas fechadas
    select max(semana) into v_sem_ant_fechada
    from public.importacoes_semanais
    where semana < p_semana;

    if v_sem_ant_fechada is not null then
      with alvos_zumbi as (
        select c.id, c.etapa as etapa_ant, c.responsavel_id as resp_ant,
          coalesce(c.ultima_semana, c.semana_entrada) as ult_sem
        from public.casos c
        where c.aberto
          and coalesce(c.ultima_semana, c.semana_entrada) < v_sem_ant_fechada
          and not exists (
            select 1 from public.importacoes_semanais i
            where i.entregador_id = c.entregador_id and i.semana in (p_semana, v_sem_ant_fechada)
          )
      ),
      arquivados as (
        update public.casos c set
          aberto = false,
          etapa = 'encerrado',
          ultimo_desfecho = 'saiu_base',
          responsavel_id = null,
          atribuido_em = null,
          visto_em = null,
          proximo_contato = null,
          reabertura_bloqueada_ate = null,
          fechado_em = now(),
          fechado_por = null
        from alvos_zumbi z
        where c.id = z.id
        returning c.id, z.etapa_ant, z.resp_ant, z.ult_sem
      )
      insert into public.eventos_caso(
        caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
        autor_id, semana_ref, motivo, detalhe
      )
      select id, 'saiu_base', etapa_ant, 'encerrado', resp_ant,
        null, p_semana, 'Ausente da base nas 2 últimas semanas fechadas',
        jsonb_build_object('ultima_semana', ult_sem)
      from arquivados
      on conflict do nothing;
    end if;
  end if;

  return total;
end
$$;

-- ============================================================================
-- 5. RPCs transacionais com auditoria em eventos_caso + quarentena (2A) + fix pegar_caso_aberto
-- ============================================================================
create or replace function public.mover_caso(p_id text, p_etapa text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_etapa_ant text;
  v_responsavel_id uuid;
  v_reabrir boolean;
  v_ativo record;
  v_etapa_nome text;
begin
  if p_etapa is null or p_etapa not in ('novo', 'em_contato', 'aguardando') then
    raise exception 'Registre um contato para encerrar o caso';
  end if;

  select entregador_id, aberto, etapa, responsavel_id
  into v_entregador_id, v_aberto, v_etapa_ant, v_responsavel_id
  from public.casos
  where id = p_id
  for update;

  if not found or not public.pode_editar_caso(v_responsavel_id) then
    raise exception 'Você não tem permissão para alterar este caso';
  end if;

  if v_etapa_ant = p_etapa and v_aberto then
    return;
  end if;

  v_reabrir := not v_aberto;

  if v_reabrir then
    select c.id, c.etapa, coalesce(col.nome, 'Sem responsável') as responsavel_nome
    into v_ativo
    from public.casos c
    left join public.colaboradores col on col.id = c.responsavel_id
    where c.entregador_id = v_entregador_id and c.aberto and c.id <> p_id
    limit 1;

    if found then
      v_etapa_nome := case v_ativo.etapa
        when 'novo' then 'Novos casos'
        when 'em_contato' then 'Em contato'
        when 'aguardando' then 'Aguardando retorno'
        else v_ativo.etapa
      end;
      raise exception 'Este entregador já possui outro caso aberto: % (etapa: % · responsável: %).',
        v_ativo.id, v_etapa_nome, v_ativo.responsavel_nome;
    end if;
  end if;

  update public.casos set
    etapa = p_etapa,
    aberto = true,
    proximo_contato = case when v_reabrir then null else proximo_contato end,
    ultimo_desfecho = case when v_reabrir then null else ultimo_desfecho end,
    reabertura_bloqueada_ate = case when v_reabrir then null else reabertura_bloqueada_ate end,
    fechado_em = case when v_reabrir then null else fechado_em end,
    fechado_por = case when v_reabrir then null else fechado_por end
  where id = p_id;

  insert into public.eventos_caso(
    caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id, autor_id, motivo
  ) values (
    p_id,
    case when v_reabrir then 'reaberto_manual' else 'movido_etapa' end,
    v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(),
    case when v_reabrir then 'Reaberto manualmente' else 'Movido de etapa' end
  );
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

create or replace function public.registrar_contato(
  p_id text,
  p_canal text,
  p_resultado text,
  p_observacao text,
  p_acao text,
  p_data date,
  p_etapa text,
  p_topico text default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_etapa_ant text;
  v_responsavel_id uuid;
  v_celular text;
  v_reabrir boolean;
  v_ativo record;
  v_etapa_nome text;
  v_hoje date;
  v_res_norm text;
  v_bloqueio date;
  v_desfecho text;
  novo_retorno date;
begin
  v_hoje := (now() at time zone 'America/Sao_Paulo')::date;
  if p_acao is null or p_acao not in ('manter', 'agendar', 'concluir')
    or p_etapa is null or p_etapa not in ('novo', 'em_contato', 'aguardando', 'recuperado', 'encerrado')
    or p_canal is null or p_canal not in ('WhatsApp', 'Telegram', 'Ligação', 'Outro')
    or nullif(trim(p_resultado), '') is null or length(p_resultado) > 100
    or length(coalesce(p_observacao, '')) > 3000
    or length(coalesce(p_topico, '')) > 100
    or (p_acao = 'agendar' and (p_data is null or p_data < v_hoje))
  then
    raise exception 'Confira os dados do atendimento';
  end if;

  select entregador_id, aberto, etapa, responsavel_id, coalesce(dados_origem->>'Celular', '')
  into v_entregador_id, v_aberto, v_etapa_ant, v_responsavel_id, v_celular
  from public.casos
  where id = p_id
  for update;

  if not found or not public.pode_editar_caso(v_responsavel_id) then
    raise exception 'Você não tem permissão para registrar atendimento neste caso';
  end if;

  v_reabrir := p_etapa in ('novo', 'em_contato', 'aguardando');
  v_res_norm := public.norm_texto(p_resultado);

  if not v_aberto and v_reabrir then
    select c.id, c.etapa, coalesce(col.nome, 'Sem responsável') as responsavel_nome
    into v_ativo
    from public.casos c
    left join public.colaboradores col on col.id = c.responsavel_id
    where c.entregador_id = v_entregador_id and c.aberto and c.id <> p_id
    limit 1;

    if found then
      v_etapa_nome := case v_ativo.etapa
        when 'novo' then 'Novos casos'
        when 'em_contato' then 'Em contato'
        when 'aguardando' then 'Aguardando retorno'
        else v_ativo.etapa
      end;
      raise exception 'Este entregador já possui outro caso aberto: % (etapa: % · responsável: %).',
        v_ativo.id, v_etapa_nome, v_ativo.responsavel_nome;
    end if;
  end if;

  if not v_reabrir then
    v_desfecho := case when p_etapa = 'recuperado' then 'recuperado_humano' else 'encerrado_manual' end;
    v_bloqueio := case
      when p_etapa = 'encerrado' and v_res_norm = 'numero invalido' then v_hoje + 30
      when p_etapa = 'encerrado' and v_res_norm = 'recusou' then v_hoje + 60
      else null
    end;
  end if;

  insert into public.contatos(caso_id, autor_id, resultado, observacao, canal, retorno, topico)
  values (
    p_id, auth.uid(), trim(p_resultado), p_observacao, p_canal,
    case when not v_reabrir or p_acao = 'concluir' then null when p_acao = 'agendar' then p_data else null end,
    nullif(trim(coalesce(p_topico, '')), '')
  );

  update public.casos set
    etapa = p_etapa,
    aberto = v_reabrir,
    proximo_contato = case
      when not v_reabrir or p_acao = 'concluir' then null
      when p_acao = 'agendar' then p_data
      else proximo_contato
    end,
    -- Ao encerrar/recuperar, libera a carteira ativa do colaborador (vai para o Log)
    responsavel_id = case when not v_reabrir then null else responsavel_id end,
    atribuido_em = case when not v_reabrir then null else atribuido_em end,
    visto_em = case when not v_reabrir then null else visto_em end,
    ultimo_desfecho = case when not v_reabrir then v_desfecho else null end,
    reabertura_bloqueada_ate = case when not v_reabrir then v_bloqueio else null end,
    fechado_em = case when not v_reabrir then now() else null end,
    fechado_por = case when not v_reabrir then auth.uid() else null end
  where id = p_id
  returning proximo_contato into novo_retorno;

  -- Mantém retorno efetivo coerente no contato recém-inserido quando ação = 'manter'
  if v_reabrir and p_acao = 'manter' and novo_retorno is not null then
    update public.contatos
    set retorno = novo_retorno
    where id = (select max(id) from public.contatos where caso_id = p_id and autor_id = auth.uid());
  end if;

  if not v_reabrir then
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, motivo, detalhe
    ) values (
      p_id,
      case when p_etapa = 'recuperado' then 'recuperado_manual' else 'fechado_manual' end,
      v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(), trim(p_resultado),
      jsonb_strip_nulls(jsonb_build_object(
        'canal', p_canal,
        'reabertura_bloqueada_ate', v_bloqueio,
        'celular_fechamento', case when v_res_norm = 'numero invalido' then nullif(v_celular, '') else null end
      ))
    );
  elsif not v_aberto then
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, motivo, detalhe
    ) values (
      p_id, 'reaberto_manual', v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(),
      trim(p_resultado), jsonb_build_object('canal', p_canal)
    );
  elsif v_etapa_ant <> p_etapa then
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, motivo
    ) values (
      p_id, 'movido_etapa', v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(),
      trim(p_resultado)
    );
  end if;
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

create or replace function public.distribuir_lote(p_casos jsonb, p_responsavel uuid, p_titulo text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_lote uuid;
  v_aviso uuid;
  v_total integer;
  v_caso record;
  v_item jsonb;
  v_escopo text;
begin
  if not public.tem_permissao('distribuicao.atribuir') then
    raise exception 'Atribuição reservada a cargos com permissão de distribuição';
  end if;
  v_escopo := public.escopo_usuario();
  if jsonb_typeof(p_casos) is distinct from 'array' then raise exception 'Seleção inválida'; end if;
  v_total = jsonb_array_length(p_casos);
  if v_total not between 1 and 50 or nullif(trim(p_titulo), '') is null or length(trim(p_titulo)) > 120
    or not exists (
      select 1 from public.colaboradores c
      where c.id = p_responsavel and c.ativo
        and not exists (
          select 1 from public.cargo_permissoes cp
          where cp.cargo_codigo = c.papel and cp.permissao_chave = 'dashboard.ocultar_da_equipe'
        )
    )
    or (select count(distinct x->>'id') from jsonb_array_elements(p_casos) x) <> v_total
  then raise exception 'Selecione até 50 casos, um título e um colaborador ativo válido'; end if;

  if v_escopo = 'equipe' and not public.mesma_equipe(p_responsavel) then
    raise exception 'Seu cargo só permite distribuir casos para membros da sua equipe';
  end if;
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não permite distribuir casos';
  end if;

  perform 1 from public.casos where id in (select x->>'id' from jsonb_array_elements(p_casos) x) order by id for update;
  for v_item in select value from jsonb_array_elements(p_casos) loop
    select * into v_caso from public.casos where id = v_item->>'id';
    if not found or not v_caso.aberto or v_caso.responsavel_id = p_responsavel
      or not (v_item ? 'responsavel_id')
      or v_caso.responsavel_id is distinct from (v_item->>'responsavel_id')::uuid
    then raise exception 'Um caso mudou de responsável ou foi encerrado. Atualize a seleção e revise novamente.'; end if;

    if v_escopo = 'equipe' and not (
      public.mesma_equipe(v_caso.responsavel_id)
      or (v_caso.responsavel_id is null and public.tem_permissao('carteira.ver_sem_responsavel'))
    ) then
      raise exception 'Você só pode mover casos da sua equipe ou da fila Sem responsável.';
    end if;
  end loop;

  insert into public.lotes_distribuicao(titulo, supervisor_id, responsavel_id, quantidade)
    values (trim(p_titulo), auth.uid(), p_responsavel, v_total) returning id into v_lote;
  insert into public.lote_itens(lote_id, caso_id, anterior_id, semana_entrada, ultima_semana, prioridade)
    select v_lote, id, responsavel_id, semana_entrada, coalesce(ultima_semana, semana_entrada), coalesce(prioridade_atual, prioridade)
    from public.casos where id in (select x->>'id' from jsonb_array_elements(p_casos) x);
  update public.casos set responsavel_id = p_responsavel, atribuido_em = now(), visto_em = null
    where id in (select caso_id from public.lote_itens where lote_id = v_lote);
  insert into public.atribuicoes(caso_id, supervisor_id, responsavel_id)
    select caso_id, auth.uid(), p_responsavel from public.lote_itens where lote_id = v_lote;
  insert into public.eventos_caso(
    caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id, autor_id, motivo, detalhe
  )
    select li.caso_id, 'atribuido', c.etapa, c.etapa, li.anterior_id, auth.uid(), trim(p_titulo),
      jsonb_build_object('para_id', p_responsavel, 'lote_id', v_lote)
    from public.lote_itens li
    join public.casos c on c.id = li.caso_id
    where li.lote_id = v_lote;
  insert into public.novidades(destinatario_id, tipo, lote_id) values (p_responsavel, 'lote', v_lote) returning id into v_aviso;
  insert into public.novidade_itens select v_aviso, caso_id from public.lote_itens where lote_id = v_lote;
  return v_lote;
end
$$;

create or replace function public.remover_atribuicoes(p_casos jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  total integer;
  v_escopo text;
begin
  if not public.tem_permissao('distribuicao.remover_responsavel') then
    raise exception 'Operação reservada a cargos com permissão para remover responsável';
  end if;
  v_escopo := public.escopo_usuario();
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não permite remover responsáveis';
  end if;
  if jsonb_typeof(p_casos) is distinct from 'array' then raise exception 'Seleção inválida'; end if;
  if jsonb_array_length(p_casos) not between 1 and 50 then raise exception 'Selecione de 1 a 50 casos'; end if;

  perform 1 from public.casos
    where id in (select item->>'id' from jsonb_array_elements(p_casos) item)
    order by id for update;

  if v_escopo = 'equipe' and exists (
    select 1 from jsonb_array_elements(p_casos) item
    where not public.mesma_equipe((item->>'responsavel_id')::uuid)
  ) then
    raise exception 'Você só pode remover o responsável de casos da sua equipe.';
  end if;

  with removidos as (
    update public.casos c set responsavel_id = null, atribuido_em = null, visto_em = null
    from jsonb_array_elements(p_casos) item
    where c.id = item->>'id' and c.aberto and c.responsavel_id = (item->>'responsavel_id')::uuid
    returning c.id, c.etapa, (item->>'responsavel_id')::uuid as anterior
  ),
  grav_rem as (
    insert into public.remocoes_atribuicao(caso_id, responsavel_anterior_id, supervisor_id)
      select id, anterior, auth.uid() from removidos
    returning caso_id
  )
  insert into public.eventos_caso(
    caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id, autor_id, motivo
  )
    select id, 'devolvido_limbo', etapa, etapa, anterior, auth.uid(), 'Responsável removido para fila Sem responsável'
    from removidos;
  get diagnostics total = row_count;
  if total <> jsonb_array_length(p_casos) then
    raise exception 'A seleção mudou. Atualize a fila e revise os responsáveis.';
  end if;
  return total;
end
$$;

create or replace function public.pegar_caso_aberto(p_caso_ativo_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_caso record;
begin
  if not public.tem_permissao('carteira.pegar_caso') then
    raise exception 'Seu cargo não permite puxar casos da fila sem responsável';
  end if;

  select id, entregador_id, aberto, etapa, responsavel_id
  into v_caso
  from public.casos
  where id = p_caso_ativo_id
  for update;

  if not found or not v_caso.aberto then
    raise exception 'Este caso não está mais aberto.';
  end if;

  if v_caso.responsavel_id is not null then
    raise exception 'Este caso já foi atribuído a outro colaborador.';
  end if;

  -- Corrigido após casos_um_por_entregador: valida histórico em atribuicoes/contatos/eventos_caso
  if not exists (
    select 1 from public.atribuicoes a where a.caso_id = v_caso.id and a.responsavel_id = auth.uid()
  ) and not exists (
    select 1 from public.contatos ct where ct.caso_id = v_caso.id and ct.autor_id = auth.uid()
  ) and not exists (
    select 1 from public.eventos_caso ev
    where ev.caso_id = v_caso.id and (ev.responsavel_anterior_id = auth.uid() or ev.autor_id = auth.uid())
  ) and not public.tem_permissao('carteira.ver_sem_responsavel') then
    raise exception 'Você só pode pegar casos sem responsável de entregadores que já estiveram na sua carteira.';
  end if;

  update public.casos
  set responsavel_id = auth.uid(),
      atribuido_em = now(),
      visto_em = now()
  where id = p_caso_ativo_id;

  insert into public.atribuicoes (caso_id, supervisor_id, responsavel_id)
  values (p_caso_ativo_id, auth.uid(), auth.uid());

  insert into public.eventos_caso(
    caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id, autor_id, motivo, detalhe
  ) values (
    p_caso_ativo_id, 'atribuido', v_caso.etapa, v_caso.etapa, null, auth.uid(),
    'Caso assumido da fila Sem responsável', jsonb_build_object('para_id', auth.uid())
  );
end
$$;

-- ============================================================================
-- 6. Leitura de histórico completo (com eventos_caso) + RPC meu_log_de_casos()
-- ============================================================================
create or replace function public.historico_completo_entregador(p_caso_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_responsavel_id uuid;
  v_desfecho text;
  v_bloqueio date;
  v_participou boolean;
  v_evolucao jsonb;
  v_contatos jsonb;
  v_eventos jsonb;
  v_ciclos integer;
begin
  select entregador_id, responsavel_id, ultimo_desfecho, reabertura_bloqueada_ate
  into v_entregador_id, v_responsavel_id, v_desfecho, v_bloqueio
  from public.casos
  where id = p_caso_id;

  if not found then
    raise exception 'Caso indisponível';
  end if;

  v_participou := exists (
    select 1 from public.atribuicoes a where a.caso_id = p_caso_id and a.responsavel_id = auth.uid()
  ) or exists (
    select 1 from public.contatos ct where ct.caso_id = p_caso_id and ct.autor_id = auth.uid()
  ) or exists (
    select 1 from public.eventos_caso ev
    where ev.caso_id = p_caso_id and (ev.responsavel_anterior_id = auth.uid() or ev.autor_id = auth.uid())
  );

  if not public.pode_ver_caso(v_responsavel_id) and not v_participou then
    raise exception 'Caso indisponível';
  end if;

  select count(*)::int into v_ciclos from public.casos where entregador_id = v_entregador_id;

  select coalesce(jsonb_agg(row_to_json(t) order by t.semana desc), '[]'::jsonb)
  into v_evolucao
  from (
    select distinct on (e.semana)
      e.caso_id, e.semana, e.prioridade, e.indicadores
    from public.evolucao_semanal e
    join public.casos c on c.id = e.caso_id
    where c.entregador_id = v_entregador_id
    order by e.semana desc, (e.caso_id = p_caso_id) desc, c.semana_entrada desc, e.caso_id desc
  ) t;

  select coalesce(jsonb_agg(row_to_json(t) order by t.criado_em desc, t.id desc), '[]'::jsonb)
  into v_contatos
  from (
    select
      ct.id, ct.caso_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      ct.canal, ct.resultado, ct.observacao, ct.criado_em, ct.retorno
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where c.entregador_id = v_entregador_id
  ) t;

  select coalesce(jsonb_agg(row_to_json(t) order by t.criado_em desc, t.id desc), '[]'::jsonb)
  into v_eventos
  from (
    select
      ev.id, ev.caso_id, ev.tipo, ev.etapa_anterior, ev.etapa_nova,
      ev.semana_ref, ev.motivo, ev.detalhe, ev.criado_em,
      coalesce(au.nome, 'Sistema') as autor_nome,
      ra.nome as responsavel_anterior_nome,
      pa.nome as para_nome
    from public.eventos_caso ev
    join public.casos c on c.id = ev.caso_id
    left join public.colaboradores au on au.id = ev.autor_id
    left join public.colaboradores ra on ra.id = ev.responsavel_anterior_id
    left join public.colaboradores pa on pa.id = case
      when (ev.detalhe->>'para_id') ~ '^[0-9a-f-]{36}$' then (ev.detalhe->>'para_id')::uuid
      else null
    end
    where c.entregador_id = v_entregador_id
  ) t;

  return jsonb_build_object(
    'entregador_id', v_entregador_id,
    'total_ciclos', v_ciclos,
    'ultimo_desfecho', v_desfecho,
    'reabertura_bloqueada_ate', v_bloqueio,
    'evolucao', v_evolucao,
    'contatos', v_contatos,
    'eventos', v_eventos
  );
end
$$;

create or replace function public.meu_log_de_casos(
  p_pagina integer default 0,
  p_busca text default null,
  p_desfecho text default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_colegas uuid[];
  v_busca text;
  v_desf text;
  v_pag integer;
  v_lim integer := 20;
  v_total integer;
  v_itens jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;
  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  v_busca := lower(nullif(trim(coalesce(p_busca, '')), ''));
  v_desf := nullif(trim(coalesce(p_desfecho, '')), '');
  v_pag := greatest(0, coalesce(p_pagina, 0));

  with base as (
    select
      c.id,
      c.entregador_id,
      c.praca,
      c.semana_entrada,
      coalesce(c.ultima_semana, c.semana_entrada) as ultima_semana,
      c.motivo,
      coalesce(c.prioridade_atual, c.prioridade) as prioridade_atual,
      c.prioridade,
      c.etapa,
      c.aberto,
      c.responsavel_id,
      c.ultimo_desfecho,
      c.reabertura_bloqueada_ate,
      c.fechado_em,
      coalesce(fp.nome, case when c.ultimo_desfecho in ('saiu_monitoramento', 'saiu_base') then 'Sistema' else null end) as fechado_por_nome,
      c.dados_origem->>'NomeDriver' as nome_entregador,
      (select count(*)::int from public.contatos ct where ct.caso_id = c.id) as total_contatos,
      (
        select ev.motivo from public.eventos_caso ev
        where ev.caso_id = c.id and ev.tipo in ('fechado_manual', 'recuperado_manual', 'saiu_monitoramento', 'saiu_base')
        order by ev.criado_em desc, ev.id desc
        limit 1
      ) as motivo_fechamento
    from public.casos c
    left join public.colaboradores fp on fp.id = c.fechado_por
    where not c.aberto
      and (
        v_escopo = 'todos'
        or (v_escopo = 'equipe' and (
          c.fechado_por = any(v_colegas)
          or exists (select 1 from public.contatos ct where ct.caso_id = c.id and ct.autor_id = any(v_colegas))
          or exists (select 1 from public.atribuicoes a where a.caso_id = c.id and a.responsavel_id = any(v_colegas))
          or exists (select 1 from public.eventos_caso ev where ev.caso_id = c.id and (ev.autor_id = any(v_colegas) or ev.responsavel_anterior_id = any(v_colegas)))
        ))
        or (
          c.fechado_por = auth.uid()
          or exists (select 1 from public.contatos ct where ct.caso_id = c.id and ct.autor_id = auth.uid())
          or exists (select 1 from public.atribuicoes a where a.caso_id = c.id and a.responsavel_id = auth.uid())
          or exists (select 1 from public.eventos_caso ev where ev.caso_id = c.id and (ev.autor_id = auth.uid() or ev.responsavel_anterior_id = auth.uid()))
        )
      )
      and (v_desf is null or c.ultimo_desfecho = v_desf)
      and (v_busca is null
        or lower(c.id) like '%' || v_busca || '%'
        or lower(c.entregador_id) like '%' || v_busca || '%'
        or lower(coalesce(c.dados_origem->>'NomeDriver', '')) like '%' || v_busca || '%'
        or lower(coalesce(c.praca, '')) like '%' || v_busca || '%'
        or lower(coalesce(c.motivo, '')) like '%' || v_busca || '%')
  )
  select
    (select count(*)::int from base),
    coalesce((
      select jsonb_agg(row_to_json(pg) order by pg.fechado_em desc nulls last, pg.ultima_semana desc, pg.id)
      from (
        select * from base
        order by fechado_em desc nulls last, ultima_semana desc, id
        limit v_lim offset (v_pag * v_lim)
      ) pg
    ), '[]'::jsonb)
  into v_total, v_itens;

  return jsonb_build_object('total', coalesce(v_total, 0), 'pagina', v_pag, 'limite', v_lim, 'itens', coalesce(v_itens, '[]'::jsonb));
end
$$;

-- ============================================================================
-- 7. Analytics sem somatória inflada + crédito por contato efetivo no ciclo (3A)
-- ============================================================================
create or replace function public.painel_atendimentos(
  p_semana date,
  p_autor uuid default null,
  p_praca text default null,
  p_prioridade text default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  inicio timestamptz;
  fim timestamptz;
  inicio_ant timestamptz;
  semana_iso text;
  v_sem_atual_iso text;
  sem_atual text;
  sem_ant text;
  v_fim_comp timestamptz;
  v_escopo text;
  v_colegas uuid[];
  v_ver_livre boolean;
  v_prio_norm text;
begin
  if not public.tem_permissao('dashboard.equipe') then
    raise exception 'Acesso reservado à supervisão';
  end if;
  if p_semana is null or extract(isodow from p_semana) <> 1 then
    raise exception 'Selecione a segunda-feira da semana';
  end if;
  v_escopo := public.escopo_usuario();
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não possui escopo para visualizar o dashboard da equipe';
  end if;
  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  if v_escopo = 'equipe' and p_autor is not null and not (p_autor = any(v_colegas)) then
    raise exception 'Você só pode consultar membros da sua equipe';
  end if;
  v_ver_livre := public.tem_permissao('carteira.ver_sem_responsavel');
  v_prio_norm := nullif(public.norm_texto(p_prioridade), '');

  inicio := p_semana::timestamp at time zone 'America/Sao_Paulo';
  fim := (p_semana + 7)::timestamp at time zone 'America/Sao_Paulo';
  inicio_ant := (p_semana - 7)::timestamp at time zone 'America/Sao_Paulo';

  v_sem_atual_iso := public.semana_iso_atual();
  semana_iso := to_char(p_semana + 3, 'IYYY-"W"IW');

  -- Prefere sempre a última semana FECHADA (evita comparar W53 parcial contra W52 cheia)
  select s.semana into sem_atual from (
    select distinct semana from public.evolucao_semanal
    where semana <= semana_iso and semana < v_sem_atual_iso
    order by semana desc limit 1
  ) s;
  if sem_atual is null then
    select s.semana into sem_atual from (
      select distinct semana from public.evolucao_semanal
      where semana <= semana_iso
      order by semana desc limit 1
    ) s;
  end if;
  select s.semana into sem_ant from (
    select distinct semana from public.evolucao_semanal
    where sem_atual is not null and semana < sem_atual
    order by semana desc limit 1
  ) s;

  v_fim_comp := case
    when sem_atual is not null then (public.inicio_semana_iso(sem_atual) + 7)::timestamp at time zone 'America/Sao_Paulo'
    else fim
  end;

  return (with equipe as (
    select c.id, c.nome, c.papel from public.colaboradores c
    where c.ativo
      and not exists (
        select 1 from public.cargo_permissoes cp
        where cp.cargo_codigo = c.papel and cp.permissao_chave = 'dashboard.ocultar_da_equipe'
      )
      and (v_escopo = 'todos' or c.id = any(v_colegas))
      and (p_autor is null or c.id = p_autor)
  ),
  recorte_praca as (
    select id, entregador_id, responsavel_id, aberto, proximo_contato, atribuido_em, motivo, praca, etapa,
      semana_entrada, prioridade, prioridade_atual, visto_em,
      dados_origem->>'NomeDriver' as nome_entregador
    from public.casos
    where (p_praca is null or praca ilike '%' || p_praca || '%')
      and (v_escopo = 'todos' or responsavel_id = any(v_colegas) or (responsavel_id is null and v_ver_livre))
  ),
  recorte as (
    select * from recorte_praca
    where v_prio_norm is null or public.norm_texto(coalesce(prioridade_atual, prioridade)) = v_prio_norm
  ),
  contatos as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio and t.criado_em < fim
      and (v_escopo = 'todos' or t.autor_id = any(v_colegas))
      and (p_autor is null or t.autor_id = p_autor)
  ),
  contatos_ant as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio_ant and t.criado_em < inicio
      and (v_escopo = 'todos' or t.autor_id = any(v_colegas))
      and (p_autor is null or t.autor_id = p_autor)
  ),
  recebidos as (
    select a.responsavel_id, a.caso_id, a.criado_em, primeiro.criado_em as primeiro_em
    from public.atribuicoes a join recorte c on c.id = a.caso_id
    left join lateral (
      select t.criado_em from public.contatos t
      where t.caso_id = a.caso_id and t.autor_id = a.responsavel_id and t.criado_em >= a.criado_em and t.criado_em < fim
        and not exists(select 1 from public.atribuicoes posterior
          where posterior.caso_id = a.caso_id and posterior.id > a.id and posterior.criado_em <= t.criado_em)
      order by t.criado_em limit 1
    ) primeiro on true
    where a.criado_em >= inicio and a.criado_em < fim
      and (v_escopo = 'todos' or a.responsavel_id = any(v_colegas))
  ),
  fila as (
    select c.*, case when c.proximo_contato < (now() at time zone 'America/Sao_Paulo')::date then 'Vencido'
      when c.proximo_contato = (now() at time zone 'America/Sao_Paulo')::date then 'Hoje'
      else 'Sem tentativa' end as situacao
    from recorte c
    where c.aberto and c.responsavel_id is not null
      and (p_autor is null or c.responsavel_id = p_autor)
      and (v_escopo = 'todos' or c.responsavel_id = any(v_colegas))
      and (c.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date
        or not exists(select 1 from public.contatos t
          where t.caso_id = c.id and t.autor_id = c.responsavel_id
            and (c.atribuido_em is null or t.criado_em >= c.atribuido_em)))
  ),
  -- Comparativo da base SEM viés de sobrevivência (filtra p_prioridade em ep.prioridade)
  -- e crédito ancorado em quem realizou o contato efetivo mais recente nos 45 dias até o fim de sem_atual
  base_comp as (
    select
      c.id,
      cred.autor_id as autor_credito,
      (not prod_ant and prod_at) as voltou_rodar,
      (p_at = 4 and p_ant < 4) as virou_monitoramento,
      (prod_at and ((p_at > p_ant) or (p_at = p_ant and (sh_at > sh_ant or (sh_at = sh_ant and ped_at > ped_ant))))) as melhorou,
      (p_at < 4 and ((p_at < p_ant) or (p_at = p_ant and (sh_at < sh_ant or (sh_at = sh_ant and ped_at < ped_ant))))) as piorou,
      (cred.autor_id is not null) as teve_contato
    from recorte_praca c
    join public.evolucao_semanal ea on ea.caso_id = c.id and ea.semana = sem_atual
    join public.evolucao_semanal ep on ep.caso_id = c.id and ep.semana = sem_ant
    left join lateral (
      select ct.autor_id
      from public.contatos ct
      where ct.caso_id = c.id
        and ct.criado_em < v_fim_comp
        and ct.criado_em >= (v_fim_comp - interval '45 days')
        and (v_escopo = 'todos' or ct.autor_id = any(v_colegas))
      order by ct.criado_em desc, ct.id desc
      limit 1
    ) cred on true
    cross join lateral (
      select
        public.num_ptbr(ea.indicadores->>'horas_online') as sh_at,
        public.num_ptbr(ep.indicadores->>'horas_online') as sh_ant,
        public.num_ptbr(ea.indicadores->>'pedidos') as ped_at,
        public.num_ptbr(ep.indicadores->>'pedidos') as ped_ant,
        public.teve_producao_efetiva(ea.indicadores->>'horas_online', ea.indicadores->>'pedidos') as prod_at,
        public.teve_producao_efetiva(ep.indicadores->>'horas_online', ep.indicadores->>'pedidos') as prod_ant,
        case public.norm_texto(ea.prioridade)
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_at,
        case public.norm_texto(ep.prioridade)
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_ant
    ) m
    where sem_atual is not null and sem_ant is not null
      and (v_prio_norm is null or public.norm_texto(ep.prioridade) = v_prio_norm)
      and (p_autor is null or cred.autor_id = p_autor)
  )
  select jsonb_build_object(
    'equipe', coalesce((select jsonb_agg(jsonb_build_object(
      'id', e.id, 'nome', e.nome, 'papel', e.papel,
      'ativos_total', (select count(*) from recorte c where c.aberto and c.responsavel_id = e.id),
      'novos_nao_vistos', (select count(*) from recorte c where c.aberto and c.responsavel_id = e.id and c.atribuido_em is not null and c.visto_em is null),
      'recebidos', (select count(distinct caso_id) from recebidos where responsavel_id = e.id),
      'ainda_atribuidos', (select count(*) from recorte c
        where c.aberto and c.responsavel_id = e.id and c.atribuido_em >= inicio and c.atribuido_em < fim),
      'pendentes_na_carteira', (select count(*) from recorte c
        where c.aberto and c.responsavel_id = e.id and c.atribuido_em >= inicio and c.atribuido_em < fim
          and not exists(select 1 from public.contatos t
            where t.caso_id = c.id and t.autor_id = e.id and t.criado_em >= c.atribuido_em)),
      'sem_tentativa', (select count(*) from (select caso_id from recebidos where responsavel_id = e.id group by caso_id having count(primeiro_em) = 0) pendentes),
      'atendidos', (select count(distinct caso_id) from contatos where autor_id = e.id),
      'atendidos_anterior', (select count(distinct caso_id) from contatos_ant where autor_id = e.id),
      'tentativas', (select count(*) from contatos where autor_id = e.id),
      'mediana_horas', (select percentile_cont(0.5) within group(order by extract(epoch from primeiro_em - criado_em) / 3600) from recebidos where responsavel_id = e.id and primeiro_em is not null),
      'vencidos', (select count(*) from fila where responsavel_id = e.id and situacao = 'Vencido'),
      'hoje', (select count(*) from fila where responsavel_id = e.id and situacao = 'Hoje'),
      'voltaram_a_rodar', (select count(*) from base_comp b where b.voltou_rodar and b.autor_credito = e.id),
      'melhoraram', (select count(*) from base_comp b where b.melhorou and b.autor_credito = e.id),
      'resultados', coalesce((select jsonb_object_agg(resultado, total) from
        (select resultado, count(*) total from contatos where autor_id = e.id group by resultado) r), '{}'::jsonb)
    ) order by e.nome, e.id) from equipe e), '[]'::jsonb),
    'resumo_semana', jsonb_build_object(
      'atendidos', (select count(distinct caso_id) from contatos),
      'atendidos_anterior', (select count(distinct caso_id) from contatos_ant),
      'tentativas', (select count(*) from contatos),
      'tentativas_anterior', (select count(*) from contatos_ant),
      -- Entregadores únicos que responderam (evita inflar quando 1 driver responde 3x)
      'responderam', (select count(distinct caso_id) from contatos where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')),
      'tentativas_responderam', (select count(*) from contatos where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')),
      'declararam_retorno', (select count(distinct caso_id) from contatos where resultado = 'Retornou à operação'),
      'resultados', coalesce((select jsonb_object_agg(resultado, total) from
        (select resultado, count(*) total from contatos group by resultado) r), '{}'::jsonb)
    ),
    'comparativo_base', jsonb_build_object(
      'disponivel', (sem_atual is not null and sem_ant is not null),
      'semana_atual', sem_atual,
      'semana_anterior', sem_ant,
      'parcial', (sem_atual is not null and sem_atual >= v_sem_atual_iso),
      'comparados', (select count(*) from base_comp),
      'voltaram_a_rodar', (select count(*) from base_comp where voltou_rodar),
      'voltaram_atendidos', (select count(*) from base_comp where voltou_rodar and teve_contato),
      'foram_monitoramento', (select count(*) from base_comp where virou_monitoramento),
      'melhoraram', (select count(*) from base_comp where melhorou),
      'pioraram', (select count(*) from base_comp where piorou)
    ),
    'fila_total', (select count(*)::int from fila),
    'fila', coalesce((select jsonb_agg(jsonb_build_object(
      'id', f.id, 'entregador_id', f.entregador_id, 'praca', f.praca, 'motivo', f.motivo, 'etapa', f.etapa, 'aberto', f.aberto,
      'responsavel_id', f.responsavel_id, 'responsavel', col.nome, 'semana_entrada', f.semana_entrada,
      'prioridade', f.prioridade, 'proximo_contato', f.proximo_contato, 'situacao', f.situacao,
      'nome_entregador', f.nome_entregador
    ) order by case f.situacao when 'Vencido' then 1 when 'Hoje' then 2 else 3 end, f.proximo_contato nulls last, f.id)
    from (select * from fila order by case situacao when 'Vencido' then 1 when 'Hoje' then 2 else 3 end, proximo_contato nulls last, id limit 20) f
    join equipe col on col.id = f.responsavel_id), '[]'::jsonb)
  ));
end
$$;

-- resumo_semanal_insights e chamados_da_semana passam a respeitar p_praca e p_prioridade
drop function if exists public.resumo_semanal_insights(date, uuid);
drop function if exists public.resumo_semanal_insights(date, uuid, text, text);

create or replace function public.resumo_semanal_insights(
  p_semana date,
  p_autor uuid default null,
  p_praca text default null,
  p_prioridade text default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_pode_equipe boolean;
  v_colegas uuid[];
  v_autor uuid;
  v_praca text;
  v_prio text;
  v_segunda date;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_inicio_ant timestamptz;
  v_resumo jsonb;
  v_topicos jsonb;
  v_por_colaborador jsonb;
  v_por_dia jsonb;
  v_resultados jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  v_pode_equipe := public.tem_permissao('dashboard.equipe') and v_escopo in ('equipe', 'todos');
  v_autor := case
    when v_escopo = 'todos' and v_pode_equipe then p_autor
    when v_escopo = 'equipe' and v_pode_equipe then
      case when p_autor is not null and (p_autor = any(v_colegas)) then p_autor else null end
    else auth.uid()
  end;
  v_praca := nullif(trim(coalesce(p_praca, '')), '');
  v_prio := nullif(public.norm_texto(p_prioridade), '');

  v_segunda := date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_inicio := (v_segunda::timestamp at time zone 'America/Sao_Paulo');
  v_fim := v_inicio + interval '7 days';
  v_inicio_ant := v_inicio - interval '7 days';

  with eventos as (
    select
      'retencao'::text as origem,
      ct.caso_id as registro_id,
      coalesce(nullif(c.dados_origem->>'NomeDriver', ''), c.entregador_id) as entregador,
      ct.autor_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      'contato'::text as tipo,
      ct.resultado,
      ct.observacao,
      public.classificar_topico(ct.topico, ct.resultado, ct.observacao) as topico,
      ct.criado_em,
      (ct.criado_em at time zone 'America/Sao_Paulo')::date as dia_sp
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where ct.criado_em >= v_inicio and ct.criado_em < v_fim
      and (
        (v_autor is not null and ct.autor_id = v_autor)
        or (v_autor is null and (v_escopo = 'todos' or ct.autor_id = any(v_colegas)))
      )
      and (v_praca is null or c.praca ilike '%' || v_praca || '%')
      and (v_prio is null or public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = v_prio)
  ),
  anteriores as (
    select
      (select count(distinct ct.caso_id)::int
       from public.contatos ct
       join public.casos c on c.id = ct.caso_id
       where ct.criado_em >= v_inicio_ant and ct.criado_em < v_inicio
         and (
           (v_autor is not null and ct.autor_id = v_autor)
           or (v_autor is null and (v_escopo = 'todos' or ct.autor_id = any(v_colegas)))
         )
         and (v_praca is null or c.praca ilike '%' || v_praca || '%')
         and (v_prio is null or public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = v_prio)
      ) as retencao_anterior
  ),
  resumo_calc as (
    select
      count(distinct registro_id)::int as retencao_entregadores,
      count(*)::int as retencao_contatos,
      count(*)::int as total_contatos,
      count(distinct registro_id) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as responderam,
      count(*) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as tentativas_responderam,
      count(distinct registro_id) filter (where topico is not null)::int as topicos_entregadores_unicos
    from eventos
  ),
  dias_serie as (
    select gs as idx, (v_segunda + gs) as dia, (array['Seg','Ter','Qua','Qui','Sex','Sáb','Dom'])[gs + 1] as rotulo
    from generate_series(0, 6) as gs
  ),
  dias_calc as (
    select d.idx, d.dia::text as dia, d.rotulo, count(e.registro_id)::int as contatos, count(distinct e.registro_id)::int as entregadores
    from dias_serie d left join eventos e on e.dia_sp = d.dia
    group by d.idx, d.dia, d.rotulo
  ),
  resultados_calc as (select resultado, count(*)::int as qtd from eventos group by resultado),
  topicos_calc as (
    select e.topico, count(distinct e.registro_id)::int as total, count(distinct e.registro_id)::int as retencao, 0::int as novos,
      coalesce((select jsonb_agg(ex) from (
        select e2.entregador, e2.autor_nome as autor, e2.origem, left(e2.observacao, 160) as observacao
        from eventos e2 where e2.topico = e.topico and nullif(trim(coalesce(e2.observacao, '')), '') is not null
        order by e2.criado_em desc limit 3
      ) ex), '[]'::jsonb) as exemplos
    from eventos e where e.topico is not null group by e.topico
  ),
  colab_base as (
    select e.autor_id as id, max(e.autor_nome) as nome,
      count(distinct e.registro_id)::int as retencao_chamados, count(*)::int as retencao_contatos,
      0::int as novos_chamados, 0::int as novos_verificados, count(distinct e.registro_id)::int as total_chamados
    from eventos e group by e.autor_id
  ),
  colab_topicos as (
    select t.autor_id, jsonb_agg(jsonb_build_object('topico', t.topico, 'total', t.qtd) order by t.qtd desc, t.topico) as topicos
    from (select autor_id, topico, count(distinct registro_id)::int as qtd from eventos where topico is not null group by autor_id, topico) t
    group by t.autor_id
  )
  select
    jsonb_build_object(
      'retencao_entregadores', r.retencao_entregadores, 'retencao_contatos', r.retencao_contatos,
      'novos_entregadores', 0, 'novos_contatos', 0, 'novos_verificados', 0,
      'total_chamados', r.retencao_entregadores, 'total_chamados_anterior', a.retencao_anterior,
      'retencao_anterior', a.retencao_anterior, 'novos_anterior', 0,
      'total_contatos', r.total_contatos, 'responderam', r.responderam,
      'tentativas_responderam', r.tentativas_responderam,
      'topicos_entregadores_unicos', r.topicos_entregadores_unicos
    ),
    coalesce((select jsonb_agg(row_to_json(t) order by t.total desc, t.topico) from topicos_calc t), '[]'::jsonb),
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', cb.id, 'nome', cb.nome,
        'retencao_chamados', cb.retencao_chamados, 'retencao_contatos', cb.retencao_contatos,
        'novos_chamados', cb.novos_chamados, 'novos_verificados', cb.novos_verificados,
        'total_chamados', cb.total_chamados, 'topicos', coalesce(ct.topicos, '[]'::jsonb)
      ) order by cb.total_chamados desc, cb.nome)
      from colab_base cb left join colab_topicos ct on ct.autor_id = cb.id
    ), '[]'::jsonb),
    coalesce((select jsonb_agg(row_to_json(d) order by d.idx) from dias_calc d), '[]'::jsonb),
    coalesce((select jsonb_object_agg(resultado, qtd) from resultados_calc), '{}'::jsonb)
  into v_resumo, v_topicos, v_por_colaborador, v_por_dia, v_resultados
  from resumo_calc r, anteriores a;

  return jsonb_build_object(
    'resumo', v_resumo, 'topicos', v_topicos,
    'por_colaborador', v_por_colaborador, 'por_dia', v_por_dia, 'resultados', v_resultados
  );
end
$$;

drop function if exists public.chamados_da_semana(date, uuid, text, text, text, integer, integer);
drop function if exists public.chamados_da_semana(date, uuid, text, text, text, integer, integer, text, text);

create or replace function public.chamados_da_semana(
  p_semana date,
  p_autor uuid default null,
  p_origem text default 'todos',
  p_topico text default null,
  p_busca text default null,
  p_pagina integer default 0,
  p_limite integer default 20,
  p_praca text default null,
  p_prioridade text default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_pode_equipe boolean;
  v_colegas uuid[];
  v_autor uuid;
  v_praca text;
  v_prio text;
  v_segunda date;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_busca text;
  v_lim integer;
  v_off integer;
  v_pag integer;
  v_total integer;
  v_itens jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  v_pode_equipe := public.tem_permissao('dashboard.equipe') and v_escopo in ('equipe', 'todos');
  v_autor := case
    when v_escopo = 'todos' and v_pode_equipe then p_autor
    when v_escopo = 'equipe' and v_pode_equipe then
      case when p_autor is not null and (p_autor = any(v_colegas)) then p_autor else null end
    else auth.uid()
  end;
  v_praca := nullif(trim(coalesce(p_praca, '')), '');
  v_prio := nullif(public.norm_texto(p_prioridade), '');

  v_segunda := date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_inicio := (v_segunda::timestamp at time zone 'America/Sao_Paulo');
  v_fim := v_inicio + interval '7 days';
  v_busca := lower(nullif(trim(coalesce(p_busca, '')), ''));
  v_lim := greatest(1, least(coalesce(p_limite, 20), 50));
  v_pag := greatest(0, coalesce(p_pagina, 0));
  v_off := v_pag * v_lim;

  with filtrados as (
    select
      'retencao'::text as origem,
      ct.id::text as evento_id,
      ct.caso_id as registro_id,
      c.entregador_id,
      coalesce(nullif(c.dados_origem->>'NomeDriver', ''), c.entregador_id) as nome,
      c.praca,
      c.etapa,
      c.aberto,
      c.responsavel_id,
      c.semana_entrada,
      c.motivo,
      coalesce(c.prioridade_atual, c.prioridade) as prioridade,
      c.proximo_contato,
      ct.autor_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      'contato'::text as tipo,
      ct.canal,
      ct.resultado,
      public.classificar_topico(ct.topico, ct.resultado, ct.observacao) as topico,
      ct.observacao,
      ct.criado_em
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where ct.criado_em >= v_inicio and ct.criado_em < v_fim
      and coalesce(p_origem, 'todos') in ('todos', 'retencao')
      and (
        (v_autor is not null and ct.autor_id = v_autor)
        or (v_autor is null and (v_escopo = 'todos' or ct.autor_id = any(v_colegas)))
      )
      and (v_praca is null or c.praca ilike '%' || v_praca || '%')
      and (v_prio is null or public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = v_prio)
      and (nullif(trim(coalesce(p_topico, '')), '') is null or public.classificar_topico(ct.topico, ct.resultado, ct.observacao) = trim(p_topico))
      and (v_busca is null
        or lower(coalesce(c.dados_origem->>'NomeDriver', '')) like '%' || v_busca || '%'
        or lower(c.entregador_id) like '%' || v_busca || '%'
        or lower(c.id) like '%' || v_busca || '%'
        or lower(coalesce(ct.observacao, '')) like '%' || v_busca || '%'
        or lower(coalesce(col.nome, '')) like '%' || v_busca || '%')
  )
  select
    (select count(*)::int from filtrados),
    coalesce((
      select jsonb_agg(row_to_json(pg) order by pg.criado_em desc, pg.evento_id desc)
      from (select * from filtrados order by criado_em desc, evento_id desc limit v_lim offset v_off) pg
    ), '[]'::jsonb)
  into v_total, v_itens;

  return jsonb_build_object(
    'total', coalesce(v_total, 0),
    'pagina', v_pag,
    'limite', v_lim,
    'itens', coalesce(v_itens, '[]'::jsonb)
  );
end
$$;

-- ============================================================================
-- 8. Backfill auditado e idempotente (Decisão 1A: somente semanas fechadas < semana_iso_atual)
-- ============================================================================
do $$
declare
  v_sem_atual text;
  v_ult_fechada text;
  v_penult_fechada text;
begin
  v_sem_atual := public.semana_iso_atual();
  select max(semana) into v_ult_fechada
  from public.importacoes_semanais
  where semana < v_sem_atual;

  if v_ult_fechada is null then
    return;
  end if;

  select max(semana) into v_penult_fechada
  from public.importacoes_semanais
  where semana < v_ult_fechada;

  -- (a) Fecha casos abertos cujo último registro fechado é Monitoramento puro (1A)
  with alvos_mon as (
    select
      c.id, c.etapa as etapa_ant, c.responsavel_id as resp_ant,
      coalesce(c.ultima_semana, c.semana_entrada) as ult_sem
    from public.casos c
    left join public.evolucao_semanal e
      on e.caso_id = c.id and e.semana = coalesce(c.ultima_semana, c.semana_entrada)
    left join public.importacoes_semanais i
      on i.entregador_id = c.entregador_id and i.semana = coalesce(c.ultima_semana, c.semana_entrada)
    where c.aberto
      and coalesce(c.ultima_semana, c.semana_entrada) <= v_ult_fechada
      and public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = 'monitoramento'
      and public.norm_texto(coalesce(nullif(trim(e.indicadores->>'motivo'), ''), i.dados->'colunas'->>4, c.motivo)) = 'monitoramento'
      and public.teve_producao_efetiva(
        coalesce(e.indicadores->>'horas_online', i.dados->'colunas'->>6),
        coalesce(e.indicadores->>'pedidos', i.dados->'colunas'->>10)
      )
  ),
  fechados_mon as (
    update public.casos c set
      aberto = false,
      etapa = 'encerrado',
      ultimo_desfecho = 'saiu_monitoramento',
      responsavel_id = null,
      atribuido_em = null,
      visto_em = null,
      proximo_contato = null,
      reabertura_bloqueada_ate = null,
      fechado_em = coalesce(c.fechado_em, now()),
      fechado_por = null
    from alvos_mon a
    where c.id = a.id
    returning c.id, a.etapa_ant, a.resp_ant, a.ult_sem
  )
  insert into public.eventos_caso(
    caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
    autor_id, semana_ref, motivo
  )
  select id, 'saiu_monitoramento', etapa_ant, 'encerrado', resp_ant,
    null, ult_sem, '1 semana fechada em Monitoramento puro (limpeza inicial)'
  from fechados_mon
  on conflict do nothing;

  -- (b) Arquiva zumbis ausentes nas 2 últimas semanas fechadas
  if v_penult_fechada is not null then
    with alvos_zumbi as (
      select
        c.id, c.etapa as etapa_ant, c.responsavel_id as resp_ant,
        coalesce(c.ultima_semana, c.semana_entrada) as ult_sem
      from public.casos c
      where c.aberto
        and coalesce(c.ultima_semana, c.semana_entrada) < v_penult_fechada
        and not exists (
          select 1 from public.importacoes_semanais i
          where i.entregador_id = c.entregador_id and i.semana in (v_ult_fechada, v_penult_fechada)
        )
    ),
    arquivados as (
      update public.casos c set
        aberto = false,
        etapa = 'encerrado',
        ultimo_desfecho = 'saiu_base',
        responsavel_id = null,
        atribuido_em = null,
        visto_em = null,
        proximo_contato = null,
        reabertura_bloqueada_ate = null,
        fechado_em = coalesce(c.fechado_em, now()),
        fechado_por = null
      from alvos_zumbi z
      where c.id = z.id
      returning c.id, z.etapa_ant, z.resp_ant, z.ult_sem
    )
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, semana_ref, motivo, detalhe
    )
    select id, 'saiu_base', etapa_ant, 'encerrado', resp_ant,
      null, v_ult_fechada, 'Ausente da base nas 2 últimas semanas fechadas (limpeza inicial)',
      jsonb_build_object('ultima_semana', ult_sem)
    from arquivados
    on conflict do nothing;
  end if;

  -- (c) Preenche ultimo_desfecho para casos já fechados manualmente antes da Fase 1
  update public.casos
  set ultimo_desfecho = case when etapa = 'recuperado' then 'recuperado_humano' else 'encerrado_manual' end
  where not aberto and ultimo_desfecho is null;
end
$$;

-- ============================================================================
-- 9. Grants finais + reload schema
-- ============================================================================
revoke all on function
  public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.distribuir_lote(jsonb, uuid, text),
  public.remover_atribuicoes(jsonb),
  public.pegar_caso_aberto(text),
  public.historico_completo_entregador(text),
  public.meu_log_de_casos(integer, text, text),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid, text, text),
  public.chamados_da_semana(date, uuid, text, text, text, integer, integer, text, text)
from public, anon;

grant execute on function
  public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.distribuir_lote(jsonb, uuid, text),
  public.remover_atribuicoes(jsonb),
  public.pegar_caso_aberto(text),
  public.historico_completo_entregador(text),
  public.meu_log_de_casos(integer, text, text),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid, text, text),
  public.chamados_da_semana(date, uuid, text, text, text, integer, integer, text, text)
to authenticated;

revoke all on function public.sincronizar_semana(text, jsonb) from public, anon, authenticated;
grant execute on function public.sincronizar_semana(text, jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
