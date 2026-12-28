-- Fase 1.5 (alinhamento /grill-me):
-- 1. Nova categoria no Log: 'inativo_longo' (9+ semanas sem produção), preservando casos
--    com retorno agendado futuro ou contato nos últimos 7 dias.
-- 2. Notificações consolidadas semanais ('saida_monitoramento' e 'saida_inativo') +
--    bloco saidas_automaticas em painel_atendimentos e resumo_semanal_insights.
-- 3. Rastreamento real de visualização, último contato e última abertura do chat nos cards
--    (fora e dentro) sem limpar o status "Não visualizado" quando o supervisor abre.
-- 4. RPC resumo_fila_distribuicao() para mostrar o mix real antes de distribuir lotes mistos.
begin;

-- ============================================================================
-- 1. Schema aditivo: desfecho/evento 'inativo_longo' + colunas de atividade do card
-- ============================================================================
alter table public.casos
  drop constraint if exists casos_ultimo_desfecho_check,
  add constraint casos_ultimo_desfecho_check
    check (ultimo_desfecho is null or ultimo_desfecho in (
      'recuperado_humano', 'encerrado_manual', 'saiu_monitoramento', 'saiu_base', 'inativo_longo'
    ));

alter table public.casos
  add column if not exists ultimo_contato_em timestamptz,
  add column if not exists ultimo_contato_por uuid references public.colaboradores(id),
  add column if not exists ultimo_contato_resultado text,
  add column if not exists ultimo_acesso_em timestamptz,
  add column if not exists ultimo_acesso_por uuid references public.colaboradores(id);

-- Backfill de ultimo_contato_* a partir dos contatos existentes
update public.casos c
set ultimo_contato_em = u.criado_em,
    ultimo_contato_por = u.autor_id,
    ultimo_contato_resultado = u.resultado
from (
  select distinct on (caso_id) caso_id, criado_em, autor_id, resultado
  from public.contatos
  order by caso_id, criado_em desc, id desc
) u
where u.caso_id = c.id
  and (c.ultimo_contato_em is null or c.ultimo_contato_em < u.criado_em);

-- Backfill de ultimo_acesso_* para casos antigos que já tinham visto_em ou contato
update public.casos
set ultimo_acesso_em = greatest(visto_em, ultimo_contato_em),
    ultimo_acesso_por = case
      when ultimo_contato_em is not null and (visto_em is null or ultimo_contato_em >= visto_em)
        then ultimo_contato_por
      else coalesce(ultimo_acesso_por, responsavel_id)
    end
where ultimo_acesso_em is null
  and (visto_em is not null or ultimo_contato_em is not null);

-- Trigger para manter ultimo_contato_* sempre atualizado sem joins na Carteira
create or replace function public.contatos_atualizar_ultimo()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.casos
  set ultimo_contato_em = NEW.criado_em,
      ultimo_contato_por = NEW.autor_id,
      ultimo_contato_resultado = NEW.resultado
  where id = NEW.caso_id
    and (ultimo_contato_em is null or ultimo_contato_em <= NEW.criado_em);
  return NEW;
end
$$;

drop trigger if exists contatos_ultimo_trg on public.contatos;
create trigger contatos_ultimo_trg
  after insert on public.contatos
  for each row execute function public.contatos_atualizar_ultimo();

-- Atualiza checks e índice único parcial de eventos_caso para aceitar 'inativo_longo'
do $$
declare
  v_con text;
begin
  for v_con in
    select conname from pg_constraint
    where conrelid = 'public.eventos_caso'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) like '%tipo%'
  loop
    execute format('alter table public.eventos_caso drop constraint %I', v_con);
  end loop;
end
$$;

alter table public.eventos_caso
  add constraint eventos_caso_tipo_check check (tipo in (
    'fechado_manual', 'recuperado_manual', 'saiu_monitoramento', 'saiu_base',
    'inativo_longo', 'reaberto_risco', 'reaberto_manual', 'movido_etapa',
    'atribuido', 'devolvido_limbo'
  ));

drop index if exists public.eventos_caso_auto_unico_idx;
create unique index eventos_caso_auto_unico_idx
  on public.eventos_caso (caso_id, tipo, semana_ref)
  where tipo in ('saiu_monitoramento', 'saiu_base', 'inativo_longo', 'reaberto_risco')
    and semana_ref is not null;

-- Atualiza public.novidades para suportar avisos consolidados de saída automática
do $$
declare
  v_con text;
begin
  for v_con in
    select conname from pg_constraint
    where conrelid = 'public.novidades'::regclass
      and contype in ('c', 'u')
      and (
        pg_get_constraintdef(oid) like '%tipo%'
        or pg_get_constraintdef(oid) like '%(destinatario_id, semana)%'
      )
  loop
    execute format('alter table public.novidades drop constraint %I', v_con);
  end loop;
end
$$;

alter table public.novidades
  add constraint novidades_tipo_check check (tipo in ('lote', 'semana', 'saida_monitoramento', 'saida_inativo')),
  add constraint novidades_ref_check check (
    (tipo = 'lote' and lote_id is not null and semana is null)
    or (tipo in ('semana', 'saida_monitoramento', 'saida_inativo') and semana is not null and lote_id is null)
  );

create unique index if not exists novidades_dest_tipo_semana_uidx
  on public.novidades (destinatario_id, tipo, semana)
  where tipo in ('semana', 'saida_monitoramento', 'saida_inativo') and semana is not null;

-- ============================================================================
-- 2. marcar_caso_visto(): grava última abertura do chat sem apagar "Não visualizado"
--    do responsável quando um supervisor/colega abre o caso
-- ============================================================================
create or replace function public.marcar_caso_visto(p_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_resp uuid;
  v_participou boolean;
begin
  select responsavel_id into v_resp from public.casos where id = p_id;
  if not found then
    return;
  end if;

  v_participou := exists (
    select 1 from public.atribuicoes a where a.caso_id = p_id and a.responsavel_id = auth.uid()
  ) or exists (
    select 1 from public.contatos ct where ct.caso_id = p_id and ct.autor_id = auth.uid()
  ) or exists (
    select 1 from public.eventos_caso ev
    where ev.caso_id = p_id and (ev.responsavel_anterior_id = auth.uid() or ev.autor_id = auth.uid())
  );

  if not public.pode_ver_caso(v_resp) and not v_participou then
    return;
  end if;

  update public.casos
  set ultimo_acesso_em = now(),
      ultimo_acesso_por = auth.uid(),
      visto_em = case when responsavel_id = auth.uid() then coalesce(visto_em, now()) else visto_em end
  where id = p_id;
end
$$;

-- ============================================================================
-- 3. evolucao_notificar(): ajusta ON CONFLICT para o novo índice (destinatario_id, tipo, semana)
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
    return NEW;
  end if;

  update public.casos
  set ultima_semana = NEW.semana,
      prioridade_atual = NEW.prioridade
  where id = NEW.caso_id
    and coalesce(ultima_semana, semana_entrada) <= NEW.semana;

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
    on conflict (destinatario_id, tipo, semana)
      where tipo in ('semana', 'saida_monitoramento', 'saida_inativo') and semana is not null
    do update
      set atualizado_em = clock_timestamp(),
          lida_em = null,
          removida_em = null
    returning id into v_aviso;
    insert into public.novidade_itens values (v_aviso, NEW.caso_id) on conflict do nothing;
  end if;

  return NEW;
end
$$;

-- Helper interno para registrar aviso consolidado de saída automática
create or replace function public._notificar_saida_auto(
  p_destinatario uuid,
  p_tipo text,
  p_semana text,
  p_caso_id text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_aviso uuid;
begin
  if p_destinatario is null or not exists (
    select 1 from public.colaboradores where id = p_destinatario and ativo
  ) then
    return;
  end if;
  insert into public.novidades(destinatario_id, tipo, semana)
  values (p_destinatario, p_tipo, p_semana)
  on conflict (destinatario_id, tipo, semana)
    where tipo in ('semana', 'saida_monitoramento', 'saida_inativo') and semana is not null
  do update
    set atualizado_em = clock_timestamp(),
        lida_em = null,
        removida_em = null
  returning id into v_aviso;
  insert into public.novidade_itens values (v_aviso, p_caso_id) on conflict do nothing;
end
$$;

revoke all on function public._notificar_saida_auto(uuid, text, text, text) from public, anon, authenticated;

-- ============================================================================
-- 4. sincronizar_semana(): adiciona 'inativo_longo' (9+ sem.), protege tratativa ativa
--    (retorno futuro ou contato <= 7 dias) e notifica colaborador de forma consolidada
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
  v_item record;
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

  -- 4.1 Reabertura para o limbo (apenas em semana fechada mais recente)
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
        public.num_ptbr(i.dados->'colunas'->>8) as sem_inat,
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
      where (
          -- Não reabre 'inativo_longo' enquanto permanecer zerado com 9+ sem.
          not (coalesce(desfecho_ant, '') = 'inativo_longo' and sem_inat >= 9)
        )
        and (
          reabertura_bloqueada_ate is null
          or v_hoje > reabertura_bloqueada_ate
          or (
            desfecho_ant = 'encerrado_manual'
            and ultimo_motivo_fecho = 'numero invalido'
            and tel_novo <> ''
            and tel_novo <> tel_ant
          )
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

  -- 4.3 Cria caso novo apenas em semana fechada e com menos de 9 semanas sem produção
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
      and public.num_ptbr(i.dados->'colunas'->>8) < 9
      and not exists (
        select 1 from public.casos c where c.entregador_id = i.entregador_id
      )
    on conflict do nothing;
  end if;

  -- 4.4 Atualiza dados de origem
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

  -- 4.5 Grava evolucao_semanal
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
    -- (a) Saída automática após 1 semana fechada em Monitoramento puro (1A) + aviso consolidado
    for v_item in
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
      on conflict do nothing
      returning caso_id, responsavel_anterior_id
    loop
      perform public._notificar_saida_auto(v_item.responsavel_anterior_id, 'saida_monitoramento', p_semana, v_item.caso_id);
    end loop;

    -- (a2) Inativo longo (9+ sem. sem produção) — protege retorno agendado futuro e contato <= 7 dias
    for v_item in
      with alvos_inat as (
        select c.id, c.etapa as etapa_ant, c.responsavel_id as resp_ant,
          public.num_ptbr(i.dados->'colunas'->>8)::int as sem_inat
        from public.casos c
        join public.importacoes_semanais i
          on i.semana = p_semana and i.entregador_id = c.entregador_id
        where c.aberto
          and coalesce(c.ultima_semana, c.semana_entrada) = p_semana
          and public.num_ptbr(i.dados->'colunas'->>8) >= 9
          and not (c.proximo_contato is not null and c.proximo_contato >= v_hoje)
          and not (c.ultimo_contato_em is not null and c.ultimo_contato_em >= now() - interval '7 days')
      ),
      fechados_inat as (
        update public.casos c set
          aberto = false,
          etapa = 'encerrado',
          ultimo_desfecho = 'inativo_longo',
          responsavel_id = null,
          atribuido_em = null,
          visto_em = null,
          proximo_contato = null,
          reabertura_bloqueada_ate = null,
          fechado_em = now(),
          fechado_por = null
        from alvos_inat a
        where c.id = a.id
        returning c.id, a.etapa_ant, a.resp_ant, a.sem_inat
      )
      insert into public.eventos_caso(
        caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
        autor_id, semana_ref, motivo, detalhe
      )
      select id, 'inativo_longo', etapa_ant, 'encerrado', resp_ant,
        null, p_semana, sem_inat || ' semanas sem produção',
        jsonb_build_object('semanas_inativo', sem_inat)
      from fechados_inat
      on conflict do nothing
      returning caso_id, responsavel_anterior_id
    loop
      perform public._notificar_saida_auto(v_item.responsavel_anterior_id, 'saida_inativo', p_semana, v_item.caso_id);
    end loop;

    -- (b) Zumbis ausentes nas 2 últimas semanas fechadas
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
-- 5. RPC resumo_fila_distribuicao(): mix real de todo o recorte antes de distribuir
-- ============================================================================
create or replace function public.resumo_fila_distribuicao(
  p_praca text default null,
  p_responsavel text default 'livre',
  p_semana text default null,
  p_busca text default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_colegas uuid[];
  v_praca text;
  v_sem text;
  v_busca text;
begin
  if not public.tem_permissao('distribuicao.ver') then
    raise exception 'Acesso reservado a quem distribui casos';
  end if;
  v_escopo := public.escopo_usuario();
  if v_escopo = 'proprios' then
    raise exception 'Escopo insuficiente';
  end if;
  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  v_praca := nullif(trim(coalesce(p_praca, '')), '');
  v_sem := nullif(trim(coalesce(p_semana, '')), '');
  v_busca := lower(nullif(trim(coalesce(p_busca, '')), ''));

  return (
    with base as (
      select
        public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) as prio,
        public.norm_texto(coalesce(nullif(trim(e.indicadores->>'motivo'), ''), c.motivo)) as sinal
      from public.casos c
      left join public.evolucao_semanal e
        on e.caso_id = c.id and e.semana = coalesce(c.ultima_semana, c.semana_entrada)
      where c.aberto
        and (v_escopo = 'todos'
          or c.responsavel_id = any(v_colegas)
          or (c.responsavel_id is null and public.tem_permissao('carteira.ver_sem_responsavel')))
        and (p_responsavel is null or p_responsavel = ''
          or (p_responsavel = 'livre' and c.responsavel_id is null)
          or (p_responsavel <> 'livre' and c.responsavel_id::text = p_responsavel))
        and (v_praca is null or c.praca ilike '%' || v_praca || '%')
        and (v_sem is null or coalesce(c.ultima_semana, c.semana_entrada) = v_sem)
        and (v_busca is null
          or lower(c.id) like '%' || v_busca || '%'
          or lower(c.entregador_id) like '%' || v_busca || '%'
          or lower(coalesce(c.motivo, '')) like '%' || v_busca || '%'
          or lower(coalesce(c.dados_origem->>'NomeDriver', '')) like '%' || v_busca || '%')
    )
    select jsonb_build_object(
      'total', count(*)::int,
      'alta', count(*) filter (where prio = 'alta')::int,
      'media', count(*) filter (where prio = 'media')::int,
      'reativacao', count(*) filter (where prio = 'reativacao')::int,
      'em_recuperacao', count(*) filter (where prio = 'monitoramento' and sinal = 'em recuperacao')::int,
      'historico_insuficiente', count(*) filter (where prio = 'monitoramento' and sinal = 'historico insuficiente')::int,
      'monitoramento_outro', count(*) filter (where prio = 'monitoramento' and sinal not in ('em recuperacao', 'historico insuficiente'))::int
    )
    from base
  );
end
$$;

-- ============================================================================
-- 6. Atualiza historico_completo_entregador() e meu_log_de_casos() com atividade do card
-- ============================================================================
create or replace function public.historico_completo_entregador(p_caso_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_caso record;
  v_participou boolean;
  v_evolucao jsonb;
  v_contatos jsonb;
  v_eventos jsonb;
  v_ciclos integer;
begin
  select
    c.entregador_id, c.responsavel_id, c.ultimo_desfecho, c.reabertura_bloqueada_ate,
    c.visto_em, c.ultimo_contato_em, c.ultimo_contato_resultado,
    uc.nome as ultimo_contato_por_nome,
    c.ultimo_acesso_em,
    ua.nome as ultimo_acesso_por_nome
  into v_caso
  from public.casos c
  left join public.colaboradores uc on uc.id = c.ultimo_contato_por
  left join public.colaboradores ua on ua.id = c.ultimo_acesso_por
  where c.id = p_caso_id;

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

  if not public.pode_ver_caso(v_caso.responsavel_id) and not v_participou then
    raise exception 'Caso indisponível';
  end if;

  select count(*)::int into v_ciclos from public.casos where entregador_id = v_caso.entregador_id;

  select coalesce(jsonb_agg(row_to_json(t) order by t.semana desc), '[]'::jsonb)
  into v_evolucao
  from (
    select distinct on (e.semana)
      e.caso_id, e.semana, e.prioridade, e.indicadores
    from public.evolucao_semanal e
    join public.casos c on c.id = e.caso_id
    where c.entregador_id = v_caso.entregador_id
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
    where c.entregador_id = v_caso.entregador_id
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
    where c.entregador_id = v_caso.entregador_id
  ) t;

  return jsonb_build_object(
    'entregador_id', v_caso.entregador_id,
    'total_ciclos', v_ciclos,
    'ultimo_desfecho', v_caso.ultimo_desfecho,
    'reabertura_bloqueada_ate', v_caso.reabertura_bloqueada_ate,
    'visto_em', v_caso.visto_em,
    'ultimo_contato_em', v_caso.ultimo_contato_em,
    'ultimo_contato_por_nome', v_caso.ultimo_contato_por_nome,
    'ultimo_contato_resultado', v_caso.ultimo_contato_resultado,
    'ultimo_acesso_em', v_caso.ultimo_acesso_em,
    'ultimo_acesso_por_nome', v_caso.ultimo_acesso_por_nome,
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
      c.id, c.entregador_id, c.praca, c.semana_entrada,
      coalesce(c.ultima_semana, c.semana_entrada) as ultima_semana,
      c.motivo, coalesce(c.prioridade_atual, c.prioridade) as prioridade_atual,
      c.prioridade, c.etapa, c.aberto, c.responsavel_id,
      c.ultimo_desfecho, c.reabertura_bloqueada_ate, c.fechado_em,
      c.ultimo_contato_em, c.ultimo_contato_resultado, c.ultimo_acesso_em, c.visto_em,
      coalesce(fp.nome, case when c.ultimo_desfecho in ('saiu_monitoramento', 'saiu_base', 'inativo_longo') then 'Sistema' else null end) as fechado_por_nome,
      c.dados_origem->>'NomeDriver' as nome_entregador,
      (select count(*)::int from public.contatos ct where ct.caso_id = c.id) as total_contatos,
      (
        select ev.motivo from public.eventos_caso ev
        where ev.caso_id = c.id and ev.tipo in ('fechado_manual', 'recuperado_manual', 'saiu_monitoramento', 'saiu_base', 'inativo_longo')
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
-- 7. Adiciona saidas_automaticas em painel_atendimentos e resumo_semanal_insights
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
  v_saidas jsonb;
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

  select jsonb_build_object(
    'saiu_monitoramento', count(*) filter (where ev.tipo = 'saiu_monitoramento')::int,
    'inativo_longo', count(*) filter (where ev.tipo = 'inativo_longo')::int,
    'saiu_base', count(*) filter (where ev.tipo = 'saiu_base')::int,
    'da_equipe', count(*) filter (where ev.responsavel_anterior_id is not null)::int
  ) into v_saidas
  from public.eventos_caso ev
  join public.casos c on c.id = ev.caso_id
  where ev.tipo in ('saiu_monitoramento', 'inativo_longo', 'saiu_base')
    and (ev.semana_ref = semana_iso or (ev.semana_ref is null and ev.criado_em >= inicio and ev.criado_em < fim))
    and (p_praca is null or c.praca ilike '%' || p_praca || '%')
    and (p_autor is null or ev.responsavel_anterior_id = p_autor)
    and (v_escopo = 'todos'
      or ev.responsavel_anterior_id = any(v_colegas)
      or (ev.responsavel_anterior_id is null and v_ver_livre));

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
    'saidas_automaticas', coalesce(v_saidas, '{"saiu_monitoramento":0,"inativo_longo":0,"saiu_base":0,"da_equipe":0}'::jsonb),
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
  v_semana_iso text;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_inicio_ant timestamptz;
  v_resumo jsonb;
  v_topicos jsonb;
  v_por_colaborador jsonb;
  v_por_dia jsonb;
  v_resultados jsonb;
  v_saidas jsonb;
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
  v_semana_iso := to_char(v_segunda + 3, 'IYYY-"W"IW');
  v_inicio := (v_segunda::timestamp at time zone 'America/Sao_Paulo');
  v_fim := v_inicio + interval '7 days';
  v_inicio_ant := v_inicio - interval '7 days';

  select jsonb_build_object(
    'saiu_monitoramento', count(*) filter (where ev.tipo = 'saiu_monitoramento')::int,
    'inativo_longo', count(*) filter (where ev.tipo = 'inativo_longo')::int,
    'saiu_base', count(*) filter (where ev.tipo = 'saiu_base')::int
  ) into v_saidas
  from public.eventos_caso ev
  join public.casos c on c.id = ev.caso_id
  where ev.tipo in ('saiu_monitoramento', 'inativo_longo', 'saiu_base')
    and (ev.semana_ref = v_semana_iso or (ev.semana_ref is null and ev.criado_em >= v_inicio and ev.criado_em < v_fim))
    and (
      (v_autor is not null and ev.responsavel_anterior_id = v_autor)
      or (v_autor is null and (v_escopo = 'todos' or ev.responsavel_anterior_id = any(v_colegas)))
    )
    and (v_praca is null or c.praca ilike '%' || v_praca || '%');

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
    'por_colaborador', v_por_colaborador, 'por_dia', v_por_dia, 'resultados', v_resultados,
    'saidas_automaticas', coalesce(v_saidas, '{"saiu_monitoramento":0,"inativo_longo":0,"saiu_base":0}'::jsonb)
  );
end
$$;

-- ============================================================================
-- 8. Backfill seguro de 'inativo_longo' (9+ sem. sem produção) + avisos consolidados
-- ============================================================================
do $$
declare
  v_sem_atual text;
  v_ult_fechada text;
  v_hoje date;
  v_item record;
begin
  v_hoje := (now() at time zone 'America/Sao_Paulo')::date;
  v_sem_atual := public.semana_iso_atual();
  select max(semana) into v_ult_fechada
  from public.importacoes_semanais
  where semana < v_sem_atual;

  if v_ult_fechada is null then
    return;
  end if;

  for v_item in
    with alvos as (
      select
        c.id, c.etapa as etapa_ant, c.responsavel_id as resp_ant,
        coalesce(c.ultima_semana, c.semana_entrada) as ult_sem,
        public.num_ptbr(coalesce(e.indicadores->>'semanas_inativo', i.dados->'colunas'->>8))::int as sem_inat
      from public.casos c
      left join public.evolucao_semanal e
        on e.caso_id = c.id and e.semana = coalesce(c.ultima_semana, c.semana_entrada)
      left join public.importacoes_semanais i
        on i.entregador_id = c.entregador_id and i.semana = coalesce(c.ultima_semana, c.semana_entrada)
      where c.aberto
        and coalesce(c.ultima_semana, c.semana_entrada) <= v_ult_fechada
        and public.num_ptbr(coalesce(e.indicadores->>'semanas_inativo', i.dados->'colunas'->>8)) >= 9
        and not (c.proximo_contato is not null and c.proximo_contato >= v_hoje)
        and not (c.ultimo_contato_em is not null and c.ultimo_contato_em >= now() - interval '7 days')
    ),
    fechados as (
      update public.casos c set
        aberto = false,
        etapa = 'encerrado',
        ultimo_desfecho = 'inativo_longo',
        responsavel_id = null,
        atribuido_em = null,
        visto_em = null,
        proximo_contato = null,
        reabertura_bloqueada_ate = null,
        fechado_em = coalesce(c.fechado_em, now()),
        fechado_por = null
      from alvos a
      where c.id = a.id
      returning c.id, a.etapa_ant, a.resp_ant, a.ult_sem, a.sem_inat
    )
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, semana_ref, motivo, detalhe
    )
    select id, 'inativo_longo', etapa_ant, 'encerrado', resp_ant,
      null, ult_sem, sem_inat || ' semanas sem produção (limpeza inicial)',
      jsonb_build_object('semanas_inativo', sem_inat)
    from fechados
    on conflict do nothing
    returning caso_id, responsavel_anterior_id, semana_ref
  loop
    perform public._notificar_saida_auto(v_item.responsavel_anterior_id, 'saida_inativo', v_item.semana_ref, v_item.caso_id);
  end loop;
end
$$;

-- ============================================================================
-- 9. Grants finais + reload schema
-- ============================================================================
revoke all on function
  public.marcar_caso_visto(text),
  public.resumo_fila_distribuicao(text, text, text, text),
  public.historico_completo_entregador(text),
  public.meu_log_de_casos(integer, text, text),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid, text, text)
from public, anon;

grant execute on function
  public.marcar_caso_visto(text),
  public.resumo_fila_distribuicao(text, text, text, text),
  public.historico_completo_entregador(text),
  public.meu_log_de_casos(integer, text, text),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid, text, text)
to authenticated;

revoke all on function public.sincronizar_semana(text, jsonb) from public, anon, authenticated;
grant execute on function public.sincronizar_semana(text, jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
