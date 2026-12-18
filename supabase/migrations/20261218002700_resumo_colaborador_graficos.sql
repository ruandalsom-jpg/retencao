-- Enriquece resumo_semanal_insights com ritmo diário (Seg a Dom) e quebra por resultado
-- para o painel individual moderno do colaborador ("Meu resumo") e cópia de relatório semanal.
begin;

create or replace function public.resumo_semanal_insights(
  p_semana date,
  p_autor uuid default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_papel text;
  v_autor uuid;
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
  select papel into v_papel from public.colaboradores where id = auth.uid();
  if v_papel is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_autor := case when v_papel in ('supervisor', 'analista_dados') then p_autor else auth.uid() end;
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
      and (v_autor is null or ct.autor_id = v_autor)
  ),
  anteriores as (
    select
      (select count(distinct ct.caso_id)::int
       from public.contatos ct
       where ct.criado_em >= v_inicio_ant and ct.criado_em < v_inicio
         and (v_autor is null or ct.autor_id = v_autor)) as retencao_anterior
  ),
  resumo_calc as (
    select
      count(distinct registro_id)::int as retencao_entregadores,
      count(*)::int as retencao_contatos,
      count(*)::int as total_contatos,
      count(*) filter (where resultado in (
        'Respondeu', 'Solicitou retorno', 'Retornou à operação'
      ))::int as responderam
    from eventos
  ),
  dias_serie as (
    select
      gs as idx,
      (v_segunda + gs) as dia,
      (array['Seg','Ter','Qua','Qui','Sex','Sáb','Dom'])[gs + 1] as rotulo
    from generate_series(0, 6) as gs
  ),
  dias_calc as (
    select
      d.idx,
      d.dia::text as dia,
      d.rotulo,
      count(e.registro_id)::int as contatos,
      count(distinct e.registro_id)::int as entregadores
    from dias_serie d
    left join eventos e on e.dia_sp = d.dia
    group by d.idx, d.dia, d.rotulo
  ),
  resultados_calc as (
    select resultado, count(*)::int as qtd
    from eventos
    group by resultado
  ),
  topicos_calc as (
    select
      e.topico,
      count(distinct e.registro_id)::int as total,
      count(distinct e.registro_id)::int as retencao,
      0::int as novos,
      coalesce(
        (select jsonb_agg(ex) from (
          select
            e2.entregador,
            e2.autor_nome as autor,
            e2.origem,
            left(e2.observacao, 160) as observacao
          from eventos e2
          where e2.topico = e.topico and nullif(trim(coalesce(e2.observacao, '')), '') is not null
          order by e2.criado_em desc
          limit 3
        ) ex),
        '[]'::jsonb
      ) as exemplos
    from eventos e
    where e.topico is not null
    group by e.topico
  ),
  colab_base as (
    select
      e.autor_id as id,
      max(e.autor_nome) as nome,
      count(distinct e.registro_id)::int as retencao_chamados,
      count(*)::int as retencao_contatos,
      0::int as novos_chamados,
      0::int as novos_verificados,
      count(distinct e.registro_id)::int as total_chamados
    from eventos e
    group by e.autor_id
  ),
  colab_topicos as (
    select
      t.autor_id,
      jsonb_agg(jsonb_build_object('topico', t.topico, 'total', t.qtd) order by t.qtd desc, t.topico) as topicos
    from (
      select autor_id, topico, count(distinct registro_id)::int as qtd
      from eventos
      where topico is not null
      group by autor_id, topico
    ) t
    group by t.autor_id
  )
  select
    jsonb_build_object(
      'retencao_entregadores', r.retencao_entregadores,
      'retencao_contatos', r.retencao_contatos,
      'novos_entregadores', 0,
      'novos_contatos', 0,
      'novos_verificados', 0,
      'total_chamados', r.retencao_entregadores,
      'total_chamados_anterior', a.retencao_anterior,
      'retencao_anterior', a.retencao_anterior,
      'novos_anterior', 0,
      'total_contatos', r.total_contatos,
      'responderam', r.responderam
    ),
    coalesce((select jsonb_agg(row_to_json(t) order by t.total desc, t.topico) from topicos_calc t), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', cb.id,
          'nome', cb.nome,
          'retencao_chamados', cb.retencao_chamados,
          'retencao_contatos', cb.retencao_contatos,
          'novos_chamados', cb.novos_chamados,
          'novos_verificados', cb.novos_verificados,
          'total_chamados', cb.total_chamados,
          'topicos', coalesce(ct.topicos, '[]'::jsonb)
        )
        order by cb.total_chamados desc, cb.nome
      )
      from colab_base cb
      left join colab_topicos ct on ct.autor_id = cb.id
    ), '[]'::jsonb),
    coalesce((select jsonb_agg(row_to_json(d) order by d.idx) from dias_calc d), '[]'::jsonb),
    coalesce((select jsonb_object_agg(resultado, qtd) from resultados_calc), '{}'::jsonb)
  into v_resumo, v_topicos, v_por_colaborador, v_por_dia, v_resultados
  from resumo_calc r, anteriores a;

  return jsonb_build_object(
    'resumo', v_resumo,
    'topicos', v_topicos,
    'por_colaborador', v_por_colaborador,
    'por_dia', v_por_dia,
    'resultados', v_resultados
  );
end
$$;

revoke all on function public.resumo_semanal_insights(date, uuid) from public, anon;
grant execute on function public.resumo_semanal_insights(date, uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
