-- Fase A+B: Dashboards auditáveis e prováveis (Veredito Juiz + /grill-me):
-- 1. num_ptbr_opt (vazio -> NULL, nunca fabrica zero) + teve_producao_efetiva (>= 1 pedido OU >= 1,0h online).
-- 2. Crédito causal sem inversão temporal: contato válido (engajado) em [inicio(sem_atual)-45d, inicio(sem_atual)).
-- 3. Melhoraram/Pioraram com régua material (±1 pedido ou ±1,0h ou Δ faixa), sem contradizer queda de pedidos,
--    simétrico inclusive para Monitoramento.
-- 4. painel_atendimentos() com p_equipe_id, saidas_automaticas alinhado a p_prioridade/escopo,
--    elegiveis_credito (para melhorTaxaId justo >= 5), responderam (únicos) por colaborador e lista de equipes.
-- 5. resumo_semanal_insights() com pendencias_carteira e evolucao_pessoal para Meu resumo.
-- 6. Nova RPC detalhe_evolucao_base() paginada para provar nominalmente cada barra.
begin;

-- ============================================================================
-- 1. Helpers numéricos sem fabricação de zero
-- ============================================================================
create or replace function public.num_ptbr_opt(p_texto text)
returns numeric language sql immutable set search_path = '' as $$
  select case
    when nullif(trim(coalesce(p_texto, '')), '') is null then null::numeric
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
    else null::numeric
  end;
$$;

-- Decisão 1/3: >= 1 pedido OU >= 1,0h online (evita ruído de 1 min com app aberto)
create or replace function public.teve_producao_efetiva(p_horas text, p_pedidos text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(public.num_ptbr_opt(p_horas), 0) >= 1.0
      or coalesce(public.num_ptbr_opt(p_pedidos), 0) >= 1;
$$;

revoke all on function public.num_ptbr_opt(text) from public, anon;
grant execute on function public.num_ptbr_opt(text) to authenticated, service_role;

-- ============================================================================
-- 2. painel_atendimentos() com causalidade estrita, régua material e p_equipe_id
-- ============================================================================
drop function if exists public.painel_atendimentos(date, uuid, text, text);
drop function if exists public.painel_atendimentos(date, uuid, text, text, uuid);

create or replace function public.painel_atendimentos(
  p_semana date,
  p_autor uuid default null,
  p_praca text default null,
  p_prioridade text default null,
  p_equipe_id uuid default null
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
  v_inicio_comp timestamptz;
  v_escopo text;
  v_colegas uuid[];
  v_membros_filtro uuid[];
  v_ver_livre boolean;
  v_prio_norm text;
  v_saidas jsonb;
  v_equipes jsonb;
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

  if v_escopo = 'todos' and p_equipe_id is not null then
    select coalesce(array_agg(em.colaborador_id), array[]::uuid[])
    into v_membros_filtro
    from public.equipe_membros em
    where em.equipe_id = p_equipe_id;
  else
    v_membros_filtro := null;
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

  v_inicio_comp := case
    when sem_atual is not null then public.inicio_semana_iso(sem_atual)::timestamp at time zone 'America/Sao_Paulo'
    else inicio
  end;

  if v_escopo = 'todos' then
    select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'nome', e.nome) order by e.nome), '[]'::jsonb)
    into v_equipes
    from public.equipes e;
  else
    v_equipes := '[]'::jsonb;
  end if;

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
    and (v_prio_norm is null or public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = v_prio_norm)
    and (p_autor is null or ev.responsavel_anterior_id = p_autor)
    and (v_membros_filtro is null or ev.responsavel_anterior_id = any(v_membros_filtro))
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
      and (v_membros_filtro is null or c.id = any(v_membros_filtro))
      and (p_autor is null or c.id = p_autor)
  ),
  recorte_praca as (
    select id, entregador_id, responsavel_id, aberto, proximo_contato, atribuido_em, motivo, praca, etapa,
      semana_entrada, prioridade, prioridade_atual, visto_em,
      dados_origem->>'NomeDriver' as nome_entregador
    from public.casos
    where (p_praca is null or praca ilike '%' || p_praca || '%')
      and (v_escopo = 'todos' or responsavel_id = any(v_colegas) or (responsavel_id is null and v_ver_livre))
      and (v_membros_filtro is null or responsavel_id = any(v_membros_filtro))
  ),
  recorte as (
    select * from recorte_praca
    where v_prio_norm is null or public.norm_texto(coalesce(prioridade_atual, prioridade)) = v_prio_norm
  ),
  contatos as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio and t.criado_em < fim
      and (v_escopo = 'todos' or t.autor_id = any(v_colegas))
      and (v_membros_filtro is null or t.autor_id = any(v_membros_filtro))
      and (p_autor is null or t.autor_id = p_autor)
  ),
  contatos_ant as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio_ant and t.criado_em < inicio
      and (v_escopo = 'todos' or t.autor_id = any(v_colegas))
      and (v_membros_filtro is null or t.autor_id = any(v_membros_filtro))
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
      and (v_membros_filtro is null or a.responsavel_id = any(v_membros_filtro))
  ),
  fila as (
    select c.*, case when c.proximo_contato < (now() at time zone 'America/Sao_Paulo')::date then 'Vencido'
      when c.proximo_contato = (now() at time zone 'America/Sao_Paulo')::date then 'Hoje'
      else 'Sem tentativa' end as situacao
    from recorte c
    where c.aberto and c.responsavel_id is not null
      and (p_autor is null or c.responsavel_id = p_autor)
      and (v_escopo = 'todos' or c.responsavel_id = any(v_colegas))
      and (v_membros_filtro is null or c.responsavel_id = any(v_membros_filtro))
      and (c.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date
        or not exists(select 1 from public.contatos t
          where t.caso_id = c.id and t.autor_id = c.responsavel_id
            and (c.atribuido_em is null or t.criado_em >= c.atribuido_em)))
  ),
  -- Causalidade estrita (Decisões 1/3, 2/3 e 3/3):
  -- - Contato engajado em [inicio(sem_atual)-45d, inicio(sem_atual))
  -- - Produção efetiva: >= 1 pedido OU >= 1,0h online (sem fabricar 0 para campo vazio)
  -- - Melhora/Piora material (±1 pedido ou ±1,0h ou Δ faixa), simétrico inclusive Monitoramento
  base_comp as (
    select
      c.id,
      cred.autor_id as autor_credito,
      (m.valid_ant and m.valid_at and not m.prod_ant and m.prod_at) as voltou_rodar,
      (m.p_at = 4 and m.p_ant < 4 and m.prod_at) as virou_monitoramento,
      (m.valid_ant and m.valid_at and m.prod_at and (
        (m.p_at > m.p_ant)
        or (m.p_at = m.p_ant and (
          (m.ped_at >= m.ped_ant + 1)
          or (m.sh_at >= m.sh_ant + 1.0 and m.ped_at >= m.ped_ant)
        ))
      )) as melhorou,
      (m.valid_ant and m.valid_at and (
        (m.prod_ant and not m.prod_at)
        or (m.p_at < m.p_ant)
        or (m.p_at = m.p_ant and (
          (m.ped_at <= m.ped_ant - 1)
          or (m.sh_at <= m.sh_ant - 1.0 and m.ped_at <= m.ped_ant)
        ))
      )) as piorou,
      (cred.autor_id is not null) as teve_contato_valido
    from public.casos c
    join public.evolucao_semanal ea on ea.caso_id = c.id and ea.semana = sem_atual
    join public.evolucao_semanal ep on ep.caso_id = c.id and ep.semana = sem_ant
    left join lateral (
      select ct.autor_id
      from public.contatos ct
      where ct.caso_id = c.id
        and ct.criado_em < v_inicio_comp
        and ct.criado_em >= (v_inicio_comp - interval '45 days')
        and ct.resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')
        and (v_escopo = 'todos' or ct.autor_id = any(v_colegas))
        and (v_membros_filtro is null or ct.autor_id = any(v_membros_filtro))
      order by ct.criado_em desc, ct.id desc
      limit 1
    ) cred on true
    cross join lateral (
      select
        public.num_ptbr_opt(ea.indicadores->>'horas_online') as sh_at_raw,
        public.num_ptbr_opt(ep.indicadores->>'horas_online') as sh_ant_raw,
        public.num_ptbr_opt(ea.indicadores->>'pedidos') as ped_at_raw,
        public.num_ptbr_opt(ep.indicadores->>'pedidos') as ped_ant_raw
    ) raw
    cross join lateral (
      select
        (raw.sh_at_raw is not null or raw.ped_at_raw is not null) as valid_at,
        (raw.sh_ant_raw is not null or raw.ped_ant_raw is not null) as valid_ant,
        coalesce(raw.sh_at_raw, 0) as sh_at,
        coalesce(raw.sh_ant_raw, 0) as sh_ant,
        coalesce(raw.ped_at_raw, 0) as ped_at,
        coalesce(raw.ped_ant_raw, 0) as ped_ant,
        (coalesce(raw.sh_at_raw, 0) >= 1.0 or coalesce(raw.ped_at_raw, 0) >= 1) as prod_at,
        (coalesce(raw.sh_ant_raw, 0) >= 1.0 or coalesce(raw.ped_ant_raw, 0) >= 1) as prod_ant,
        case public.norm_texto(ea.prioridade)
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_at,
        case public.norm_texto(ep.prioridade)
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_ant
    ) m
    where sem_atual is not null and sem_ant is not null
      and (p_praca is null or c.praca ilike '%' || p_praca || '%')
      and (v_prio_norm is null or public.norm_texto(ep.prioridade) = v_prio_norm)
      and (v_escopo = 'todos'
        or c.responsavel_id = any(v_colegas)
        or cred.autor_id = any(v_colegas)
        or (c.responsavel_id is null and v_ver_livre))
      and (v_membros_filtro is null or c.responsavel_id = any(v_membros_filtro) or cred.autor_id = any(v_membros_filtro))
  )
  select jsonb_build_object(
    'equipes', v_equipes,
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
      'responderam', (select count(distinct caso_id) from contatos where autor_id = e.id and resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')),
      'tentativas', (select count(*) from contatos where autor_id = e.id),
      'mediana_horas', (select percentile_cont(0.5) within group(order by extract(epoch from primeiro_em - criado_em) / 3600) from recebidos where responsavel_id = e.id and primeiro_em is not null),
      'vencidos', (select count(*) from fila where responsavel_id = e.id and situacao = 'Vencido'),
      'hoje', (select count(*) from fila where responsavel_id = e.id and situacao = 'Hoje'),
      'elegiveis_credito', (select count(*) from base_comp b where b.autor_credito = e.id),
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
      'elegiveis_credito', (select count(*) from base_comp where teve_contato_valido and (p_autor is null or autor_credito = p_autor)),
      'voltaram_a_rodar', (select count(*) from base_comp where voltou_rodar),
      'voltaram_atendidos', (select count(*) from base_comp where voltou_rodar and teve_contato_valido and (p_autor is null or autor_credito = p_autor)),
      'voltaram_organicos', (select count(*) from base_comp where voltou_rodar and not teve_contato_valido),
      'foram_monitoramento', (select count(*) from base_comp where virou_monitoramento and (p_autor is null or autor_credito = p_autor)),
      'melhoraram', (select count(*) from base_comp where melhorou and (p_autor is null or autor_credito = p_autor)),
      'pioraram', (select count(*) from base_comp where piorou and (p_autor is null or autor_credito = p_autor))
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

-- ============================================================================
-- 3. resumo_semanal_insights() com pendencias_carteira, evolucao_pessoal e filtro consistente
-- ============================================================================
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
  v_ver_livre boolean;
  v_autor uuid;
  v_praca text;
  v_prio text;
  v_segunda date;
  v_semana_iso text;
  v_sem_atual_iso text;
  v_sem_atual text;
  v_sem_ant text;
  v_inicio_comp timestamptz;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_inicio_ant timestamptz;
  v_hoje date;
  v_resumo jsonb;
  v_topicos jsonb;
  v_por_colaborador jsonb;
  v_por_dia jsonb;
  v_resultados jsonb;
  v_saidas jsonb;
  v_pendencias jsonb;
  v_evolucao_pessoal jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  v_ver_livre := public.tem_permissao('carteira.ver_sem_responsavel');
  v_pode_equipe := public.tem_permissao('dashboard.equipe') and v_escopo in ('equipe', 'todos');
  v_autor := case
    when v_escopo = 'todos' and v_pode_equipe then p_autor
    when v_escopo = 'equipe' and v_pode_equipe then
      case when p_autor is not null and (p_autor = any(v_colegas)) then p_autor else null end
    else auth.uid()
  end;
  v_praca := nullif(trim(coalesce(p_praca, '')), '');
  v_prio := nullif(public.norm_texto(p_prioridade), '');
  v_hoje := (now() at time zone 'America/Sao_Paulo')::date;

  v_segunda := date_trunc('week', coalesce(p_semana, v_hoje))::date;
  v_semana_iso := to_char(v_segunda + 3, 'IYYY-"W"IW');
  v_sem_atual_iso := public.semana_iso_atual();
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
      or (v_autor is null and (v_escopo = 'todos' or ev.responsavel_anterior_id = any(v_colegas) or (ev.responsavel_anterior_id is null and v_ver_livre)))
    )
    and (v_praca is null or c.praca ilike '%' || v_praca || '%')
    and (v_prio is null or public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = v_prio);

  select jsonb_build_object(
    'ativos', count(*)::int,
    'nao_vistos', count(*) filter (where c.atribuido_em is not null and c.visto_em is null)::int,
    'vencidos', count(*) filter (where c.proximo_contato < v_hoje)::int,
    'hoje', count(*) filter (where c.proximo_contato = v_hoje)::int,
    'sem_tentativa', count(*) filter (where c.proximo_contato is null and not exists (
      select 1 from public.contatos t where t.caso_id = c.id and t.autor_id = c.responsavel_id
        and (c.atribuido_em is null or t.criado_em >= c.atribuido_em)
    ))::int
  ) into v_pendencias
  from public.casos c
  where c.aberto
    and c.responsavel_id = coalesce(v_autor, auth.uid())
    and (v_praca is null or c.praca ilike '%' || v_praca || '%')
    and (v_prio is null or public.norm_texto(coalesce(c.prioridade_atual, c.prioridade)) = v_prio);

  -- Evolução causal da própria carteira (45d antes da última semana fechada até v_semana_iso)
  select s.semana into v_sem_atual from (
    select distinct semana from public.evolucao_semanal
    where semana <= v_semana_iso and semana < v_sem_atual_iso
    order by semana desc limit 1
  ) s;
  select s.semana into v_sem_ant from (
    select distinct semana from public.evolucao_semanal
    where v_sem_atual is not null and semana < v_sem_atual
    order by semana desc limit 1
  ) s;
  v_inicio_comp := case
    when v_sem_atual is not null then public.inicio_semana_iso(v_sem_atual)::timestamp at time zone 'America/Sao_Paulo'
    else v_inicio
  end;

  if v_sem_atual is not null and v_sem_ant is not null then
    select jsonb_build_object(
      'disponivel', true,
      'semana_atual', v_sem_atual,
      'semana_anterior', v_sem_ant,
      'elegiveis_credito', count(*)::int,
      'voltaram_a_rodar', count(*) filter (where m.valid_ant and m.valid_at and not m.prod_ant and m.prod_at)::int,
      'melhoraram', count(*) filter (where m.valid_ant and m.valid_at and m.prod_at and (
        m.p_at > m.p_ant or (m.p_at = m.p_ant and (m.ped_at >= m.ped_ant + 1 or (m.sh_at >= m.sh_ant + 1.0 and m.ped_at >= m.ped_ant)))
      ))::int
    ) into v_evolucao_pessoal
    from public.casos c
    join public.evolucao_semanal ea on ea.caso_id = c.id and ea.semana = v_sem_atual
    join public.evolucao_semanal ep on ep.caso_id = c.id and ep.semana = v_sem_ant
    join lateral (
      select ct.autor_id from public.contatos ct
      where ct.caso_id = c.id
        and ct.criado_em < v_inicio_comp
        and ct.criado_em >= (v_inicio_comp - interval '45 days')
        and ct.resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')
      order by ct.criado_em desc, ct.id desc
      limit 1
    ) cred on cred.autor_id = coalesce(v_autor, auth.uid())
    cross join lateral (
      select
        public.num_ptbr_opt(ea.indicadores->>'horas_online') as sh_at_raw,
        public.num_ptbr_opt(ep.indicadores->>'horas_online') as sh_ant_raw,
        public.num_ptbr_opt(ea.indicadores->>'pedidos') as ped_at_raw,
        public.num_ptbr_opt(ep.indicadores->>'pedidos') as ped_ant_raw
    ) raw
    cross join lateral (
      select
        (raw.sh_at_raw is not null or raw.ped_at_raw is not null) as valid_at,
        (raw.sh_ant_raw is not null or raw.ped_ant_raw is not null) as valid_ant,
        coalesce(raw.sh_at_raw, 0) as sh_at,
        coalesce(raw.sh_ant_raw, 0) as sh_ant,
        coalesce(raw.ped_at_raw, 0) as ped_at,
        coalesce(raw.ped_ant_raw, 0) as ped_ant,
        (coalesce(raw.sh_at_raw, 0) >= 1.0 or coalesce(raw.ped_at_raw, 0) >= 1) as prod_at,
        (coalesce(raw.sh_ant_raw, 0) >= 1.0 or coalesce(raw.ped_ant_raw, 0) >= 1) as prod_ant,
        case public.norm_texto(ea.prioridade) when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_at,
        case public.norm_texto(ep.prioridade) when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_ant
    ) m
    where (v_praca is null or c.praca ilike '%' || v_praca || '%')
      and (v_prio is null or public.norm_texto(ep.prioridade) = v_prio);
  else
    v_evolucao_pessoal := '{"disponivel":false,"elegiveis_credito":0,"voltaram_a_rodar":0,"melhoraram":0}'::jsonb;
  end if;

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
    'saidas_automaticas', coalesce(v_saidas, '{"saiu_monitoramento":0,"inativo_longo":0,"saiu_base":0}'::jsonb),
    'pendencias_carteira', coalesce(v_pendencias, '{"ativos":0,"nao_vistos":0,"vencidos":0,"hoje":0,"sem_tentativa":0}'::jsonb),
    'evolucao_pessoal', v_evolucao_pessoal
  );
end
$$;

-- ============================================================================
-- 4. RPC detalhe_evolucao_base(): prova nominal paginada de cada barra
-- ============================================================================
create or replace function public.detalhe_evolucao_base(
  p_semana date,
  p_tipo text default 'voltaram_validos',
  p_autor uuid default null,
  p_praca text default null,
  p_prioridade text default null,
  p_equipe_id uuid default null,
  p_pagina integer default 0
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_colegas uuid[];
  v_membros_filtro uuid[];
  v_ver_livre boolean;
  v_prio_norm text;
  v_autor uuid;
  v_sem_atual_iso text;
  semana_iso text;
  sem_atual text;
  sem_ant text;
  v_inicio_comp timestamptz;
  v_pag integer;
  v_lim integer := 20;
  v_total integer;
  v_itens jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;
  v_colegas := coalesce(public.colegas_equipe_ids(), array[]::uuid[]);
  v_ver_livre := public.tem_permissao('carteira.ver_sem_responsavel');

  if v_escopo = 'proprios' then
    v_autor := auth.uid();
  elsif v_escopo = 'equipe' then
    if p_autor is not null and not (p_autor = any(v_colegas)) then
      raise exception 'Você só pode consultar membros da sua equipe';
    end if;
    v_autor := p_autor;
  else
    v_autor := p_autor;
    if p_equipe_id is not null then
      select coalesce(array_agg(em.colaborador_id), array[]::uuid[]) into v_membros_filtro
      from public.equipe_membros em where em.equipe_id = p_equipe_id;
    end if;
  end if;

  v_prio_norm := nullif(public.norm_texto(p_prioridade), '');
  v_pag := greatest(0, coalesce(p_pagina, 0));
  v_sem_atual_iso := public.semana_iso_atual();
  semana_iso := to_char(date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::date + 3, 'IYYY-"W"IW');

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

  if sem_atual is null or sem_ant is null then
    return jsonb_build_object('total', 0, 'pagina', v_pag, 'limite', v_lim, 'semana_atual', sem_atual, 'semana_anterior', sem_ant, 'itens', '[]'::jsonb);
  end if;

  v_inicio_comp := public.inicio_semana_iso(sem_atual)::timestamp at time zone 'America/Sao_Paulo';

  with base as (
    select
      c.id, c.entregador_id, c.praca, c.etapa, c.aberto, c.responsavel_id,
      c.semana_entrada, c.motivo, coalesce(c.prioridade_atual, c.prioridade) as prioridade,
      c.proximo_contato,
      coalesce(nullif(c.dados_origem->>'NomeDriver', ''), c.entregador_id) as nome_entregador,
      ep.prioridade as prio_ant,
      ea.prioridade as prio_at,
      m.sh_ant, m.sh_at, m.ped_ant, m.ped_at,
      cred.autor_id as contato_autor_id,
      cred.criado_em as contato_data,
      cred.resultado as contato_resultado,
      col.nome as contato_autor_nome,
      greatest(0, coalesce(cred.qtd_autores, 0) - 1) as outros_autores_qtd,
      (m.valid_ant and m.valid_at and not m.prod_ant and m.prod_at) as voltou_rodar,
      (m.p_at = 4 and m.p_ant < 4 and m.prod_at) as virou_monitoramento,
      (m.valid_ant and m.valid_at and m.prod_at and (
        m.p_at > m.p_ant or (m.p_at = m.p_ant and (m.ped_at >= m.ped_ant + 1 or (m.sh_at >= m.sh_ant + 1.0 and m.ped_at >= m.ped_ant)))
      )) as melhorou,
      (m.valid_ant and m.valid_at and (
        (m.prod_ant and not m.prod_at) or m.p_at < m.p_ant
        or (m.p_at = m.p_ant and (m.ped_at <= m.ped_ant - 1 or (m.sh_at <= m.sh_ant - 1.0 and m.ped_at <= m.ped_ant)))
      )) as piorou
    from public.casos c
    join public.evolucao_semanal ea on ea.caso_id = c.id and ea.semana = sem_atual
    join public.evolucao_semanal ep on ep.caso_id = c.id and ep.semana = sem_ant
    left join lateral (
      select
        ct.autor_id, ct.criado_em, ct.resultado,
        (select count(distinct ct2.autor_id)::int from public.contatos ct2
         where ct2.caso_id = c.id
           and ct2.criado_em < v_inicio_comp
           and ct2.criado_em >= (v_inicio_comp - interval '45 days')
           and ct2.resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')) as qtd_autores
      from public.contatos ct
      where ct.caso_id = c.id
        and ct.criado_em < v_inicio_comp
        and ct.criado_em >= (v_inicio_comp - interval '45 days')
        and ct.resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')
        and (v_escopo = 'todos' or ct.autor_id = any(v_colegas))
        and (v_membros_filtro is null or ct.autor_id = any(v_membros_filtro))
      order by ct.criado_em desc, ct.id desc
      limit 1
    ) cred on true
    left join public.colaboradores col on col.id = cred.autor_id
    cross join lateral (
      select
        public.num_ptbr_opt(ea.indicadores->>'horas_online') as sh_at_raw,
        public.num_ptbr_opt(ep.indicadores->>'horas_online') as sh_ant_raw,
        public.num_ptbr_opt(ea.indicadores->>'pedidos') as ped_at_raw,
        public.num_ptbr_opt(ep.indicadores->>'pedidos') as ped_ant_raw
    ) raw
    cross join lateral (
      select
        (raw.sh_at_raw is not null or raw.ped_at_raw is not null) as valid_at,
        (raw.sh_ant_raw is not null or raw.ped_ant_raw is not null) as valid_ant,
        coalesce(raw.sh_at_raw, 0) as sh_at,
        coalesce(raw.sh_ant_raw, 0) as sh_ant,
        coalesce(raw.ped_at_raw, 0) as ped_at,
        coalesce(raw.ped_ant_raw, 0) as ped_ant,
        (coalesce(raw.sh_at_raw, 0) >= 1.0 or coalesce(raw.ped_at_raw, 0) >= 1) as prod_at,
        (coalesce(raw.sh_ant_raw, 0) >= 1.0 or coalesce(raw.ped_ant_raw, 0) >= 1) as prod_ant,
        case public.norm_texto(ea.prioridade) when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_at,
        case public.norm_texto(ep.prioridade) when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_ant
    ) m
    where (p_praca is null or c.praca ilike '%' || p_praca || '%')
      and (v_prio_norm is null or public.norm_texto(ep.prioridade) = v_prio_norm)
      and (v_escopo = 'todos'
        or c.responsavel_id = any(v_colegas)
        or cred.autor_id = any(v_colegas)
        or (c.responsavel_id is null and v_ver_livre))
      and (v_membros_filtro is null or c.responsavel_id = any(v_membros_filtro) or cred.autor_id = any(v_membros_filtro))
  ),
  filtrados as (
    select * from base
    where case coalesce(p_tipo, 'voltaram_validos')
      when 'voltaram' then voltou_rodar
      when 'voltaram_validos' then voltou_rodar and contato_autor_id is not null and (v_autor is null or contato_autor_id = v_autor)
      when 'voltaram_organicos' then voltou_rodar and contato_autor_id is null
      when 'melhoraram' then melhorou and (v_autor is null or contato_autor_id = v_autor)
      when 'pioraram' then piorou and (v_autor is null or contato_autor_id = v_autor)
      when 'saidos_risco' then virou_monitoramento and (v_autor is null or contato_autor_id = v_autor)
      else voltou_rodar and contato_autor_id is not null and (v_autor is null or contato_autor_id = v_autor)
    end
  )
  select
    (select count(*)::int from filtrados),
    coalesce((
      select jsonb_agg(row_to_json(pg) order by pg.ped_at desc, pg.sh_at desc, pg.id)
      from (
        select * from filtrados
        order by ped_at desc, sh_at desc, id
        limit v_lim offset (v_pag * v_lim)
      ) pg
    ), '[]'::jsonb)
  into v_total, v_itens;

  return jsonb_build_object(
    'total', coalesce(v_total, 0),
    'pagina', v_pag,
    'limite', v_lim,
    'semana_atual', sem_atual,
    'semana_anterior', sem_ant,
    'itens', coalesce(v_itens, '[]'::jsonb)
  );
end
$$;

revoke all on function
  public.painel_atendimentos(date, uuid, text, text, uuid),
  public.resumo_semanal_insights(date, uuid, text, text),
  public.detalhe_evolucao_base(date, text, uuid, text, text, uuid, integer)
from public, anon;

grant execute on function
  public.painel_atendimentos(date, uuid, text, text, uuid),
  public.resumo_semanal_insights(date, uuid, text, text),
  public.detalhe_evolucao_base(date, text, uuid, text, text, uuid, integer)
to authenticated;

notify pgrst, 'reload schema';
commit;
