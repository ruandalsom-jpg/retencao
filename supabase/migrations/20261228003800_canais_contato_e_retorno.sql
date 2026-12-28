-- Tags e métricas de retorno por canal (WhatsApp / Telegram / Ligação / Outro)
-- + marcação interativa do canal que deu certo no prontuário do entregador (dados_origem.CanalPreferido),
-- protegida contra sobrescrita pelo Power BI e auditada em eventos_caso.
begin;

alter table public.eventos_caso
  drop constraint if exists eventos_caso_tipo_check;

alter table public.eventos_caso
  add constraint eventos_caso_tipo_check check (tipo in (
    'fechado_manual', 'recuperado_manual', 'saiu_monitoramento', 'saiu_base',
    'inativo_longo', 'reaberto_risco', 'reaberto_manual', 'movido_etapa',
    'atribuido', 'devolvido_limbo', 'telefone_atualizado', 'canal_preferido_atualizado'
  ));

-- ============================================================================
-- 1. RPC definir_canal_preferido(p_id, p_canal)
-- ============================================================================
create or replace function public.definir_canal_preferido(
  p_id text,
  p_canal text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_caso public.casos%rowtype;
  v_autor_nome text;
  v_canal_limpo text;
  v_canal_ant text;
  v_origem jsonb;
  v_motivo_ev text;
begin
  if auth.uid() is null then
    raise exception 'Faça login para marcar o canal';
  end if;

  select nome into v_autor_nome
  from public.colaboradores
  where id = auth.uid() and ativo;

  if v_autor_nome is null then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;

  select * into v_caso
  from public.casos
  where id = p_id
  for update;

  if not found then
    raise exception 'Caso não encontrado';
  end if;

  if not (public.pode_editar_caso(v_caso.responsavel_id) or public.e_supervisor()) then
    raise exception 'Você não tem permissão para alterar o canal deste caso';
  end if;

  v_canal_limpo := nullif(trim(coalesce(p_canal, '')), '');
  if v_canal_limpo is not null and v_canal_limpo not in ('WhatsApp', 'Telegram', 'Ligação', 'Outro') then
    raise exception 'Canal inválido. Escolha WhatsApp, Telegram, Ligação ou Outro';
  end if;

  v_origem := coalesce(v_caso.dados_origem, '{}'::jsonb);
  v_canal_ant := nullif(trim(coalesce(v_origem->>'CanalPreferido', '')), '');

  if v_canal_limpo is null then
    v_origem := v_origem - 'CanalPreferido' - 'CanalPreferidoPor' - 'CanalPreferidoPorNome' - 'CanalPreferidoEm';
    v_motivo_ev := case
      when v_canal_ant is not null then 'Canal confirmado removido (era ' || v_canal_ant || ')'
      else 'Canal confirmado removido'
    end;
  else
    v_origem := v_origem || jsonb_build_object(
      'CanalPreferido', v_canal_limpo,
      'CanalPreferidoPor', auth.uid(),
      'CanalPreferidoPorNome', v_autor_nome,
      'CanalPreferidoEm', now()
    );
    v_motivo_ev := 'Contato confirmado por ' || v_canal_limpo;
  end if;

  update public.casos
  set dados_origem = v_origem
  where id = v_caso.id;

  insert into public.eventos_caso(caso_id, tipo, autor_id, motivo, detalhe)
  values (
    v_caso.id,
    'canal_preferido_atualizado',
    auth.uid(),
    v_motivo_ev,
    jsonb_build_object('canal_anterior', v_canal_ant, 'canal_novo', v_canal_limpo)
  );

  return jsonb_build_object(
    'ok', true,
    'dados_origem', v_origem,
    'canal_preferido', v_canal_limpo
  );
end
$$;

-- ============================================================================
-- 2. painel_atendimentos() com por_canal em resumo_semana
-- ============================================================================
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
    select t.autor_id, t.caso_id, t.resultado, coalesce(nullif(trim(t.canal), ''), 'Outro') as canal
    from public.contatos t join recorte c on c.id = t.caso_id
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
        (select resultado, count(*) total from contatos group by resultado) r), '{}'::jsonb),
      'por_canal', coalesce((select jsonb_agg(jsonb_build_object(
        'canal', ch.canal,
        'tentativas', ch.tentativas,
        'entregadores', ch.entregadores,
        'retornos', ch.retornos,
        'entregadores_retorno', ch.entregadores_retorno
      ) order by case ch.canal when 'WhatsApp' then 1 when 'Telegram' then 2 when 'Ligação' then 3 else 4 end, ch.canal)
      from (
        select
          canal,
          count(*)::int as tentativas,
          count(distinct caso_id)::int as entregadores,
          count(*) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as retornos,
          count(distinct caso_id) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as entregadores_retorno
        from contatos
        group by canal
      ) ch), '[]'::jsonb)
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
-- 3. resumo_semanal_insights() com por_canal (preservando Opção B)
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
  v_por_canal jsonb;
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
      coalesce(nullif(trim(ct.canal), ''), 'Outro') as canal,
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
  eventos_topico as (
    select e.*
    from eventos e
    where e.topico is not null
      and (
        e.topico <> 'Sem retorno / não atendeu'
        or not exists (
          select 1 from eventos e2
          where e2.registro_id = e.registro_id
            and e2.topico is not null
            and e2.topico <> 'Sem retorno / não atendeu'
        )
      )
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
  canais_calc as (
    select
      canal,
      count(*)::int as tentativas,
      count(distinct registro_id)::int as entregadores,
      count(*) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as retornos,
      count(distinct registro_id) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as entregadores_retorno
    from eventos
    group by canal
  ),
  topicos_calc as (
    select e.topico, count(distinct e.registro_id)::int as total, count(distinct e.registro_id)::int as retencao, 0::int as novos,
      coalesce((select jsonb_agg(ex) from (
        select e2.entregador, e2.autor_nome as autor, e2.origem, left(e2.observacao, 160) as observacao
        from eventos_topico e2 where e2.topico = e.topico and nullif(trim(coalesce(e2.observacao, '')), '') is not null
        order by e2.criado_em desc limit 3
      ) ex), '[]'::jsonb) as exemplos
    from eventos_topico e group by e.topico
  ),
  colab_base as (
    select e.autor_id as id, max(e.autor_nome) as nome,
      count(distinct e.registro_id)::int as retencao_chamados, count(*)::int as retencao_contatos,
      0::int as novos_chamados, 0::int as novos_verificados, count(distinct e.registro_id)::int as total_chamados
    from eventos e group by e.autor_id
  ),
  colab_topicos as (
    select t.autor_id, jsonb_agg(jsonb_build_object('topico', t.topico, 'total', t.qtd) order by t.qtd desc, t.topico) as topicos
    from (select autor_id, topico, count(distinct registro_id)::int as qtd from eventos_topico group by autor_id, topico) t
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
    coalesce((select jsonb_object_agg(resultado, qtd) from resultados_calc), '{}'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object(
      'canal', ch.canal,
      'tentativas', ch.tentativas,
      'entregadores', ch.entregadores,
      'retornos', ch.retornos,
      'entregadores_retorno', ch.entregadores_retorno
    ) order by case ch.canal when 'WhatsApp' then 1 when 'Telegram' then 2 when 'Ligação' then 3 else 4 end, ch.canal)
    from canais_calc ch), '[]'::jsonb)
  into v_resumo, v_topicos, v_por_colaborador, v_por_dia, v_resultados, v_por_canal
  from resumo_calc r, anteriores a;

  return jsonb_build_object(
    'resumo', v_resumo, 'topicos', v_topicos,
    'por_colaborador', v_por_colaborador, 'por_dia', v_por_dia, 'resultados', v_resultados,
    'por_canal', v_por_canal,
    'saidas_automaticas', coalesce(v_saidas, '{"saiu_monitoramento":0,"inativo_longo":0,"saiu_base":0}'::jsonb),
    'pendencias_carteira', coalesce(v_pendencias, '{"ativos":0,"nao_vistos":0,"vencidos":0,"hoje":0,"sem_tentativa":0}'::jsonb),
    'evolucao_pessoal', v_evolucao_pessoal
  );
end
$$;

revoke all on function
  public.definir_canal_preferido(text, text),
  public.painel_atendimentos(date, uuid, text, text, uuid),
  public.resumo_semanal_insights(date, uuid, text, text)
from public, anon;

grant execute on function
  public.definir_canal_preferido(text, text),
  public.painel_atendimentos(date, uuid, text, text, uuid),
  public.resumo_semanal_insights(date, uuid, text, text)
to authenticated;

notify pgrst, 'reload schema';
commit;
