-- Opção B — Motivos relatados priorizam motivo real sobre "Sem retorno / não atendeu":
-- Se o mesmo entregador teve tentativa "Sem retorno / não atendeu" em um dia da semana,
-- mas respondeu/informou qualquer outro motivo na mesma semana, ele sai de "Sem retorno / não atendeu"
-- e permanece apenas no(s) motivo(s) real(is).
-- Tentativas de contato (resultados / taxa de resposta) permanecem inalteradas.
begin;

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
  -- Opção B: se o mesmo entregador teve motivo real na semana, sai de "Sem retorno / não atendeu"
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

revoke all on function public.resumo_semanal_insights(date, uuid, text, text) from public, anon;
grant execute on function public.resumo_semanal_insights(date, uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
