-- Histórico unificado do entregador (todos os ciclos/casos do mesmo UUID):
-- preserva evolução semanal e histórico completo de contatos com nome do autor.
begin;

create or replace function public.historico_completo_entregador(p_caso_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_evolucao jsonb;
  v_contatos jsonb;
  v_ciclos integer;
begin
  select entregador_id into v_entregador_id
  from public.casos
  where id = p_caso_id and (responsavel_id = auth.uid() or public.e_supervisor());

  if not found then
    raise exception 'Caso indisponível';
  end if;

  select count(*)::int into v_ciclos
  from public.casos
  where entregador_id = v_entregador_id;

  select coalesce(jsonb_agg(row_to_json(t) order by t.semana desc), '[]'::jsonb)
  into v_evolucao
  from (
    select distinct on (e.semana)
      e.caso_id,
      e.semana,
      e.prioridade,
      e.indicadores
    from public.evolucao_semanal e
    join public.casos c on c.id = e.caso_id
    where c.entregador_id = v_entregador_id
    order by e.semana desc, (e.caso_id = p_caso_id) desc, c.semana_entrada desc, e.caso_id desc
  ) t;

  select coalesce(jsonb_agg(row_to_json(t) order by t.criado_em desc, t.id desc), '[]'::jsonb)
  into v_contatos
  from (
    select
      ct.id,
      ct.caso_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      ct.canal,
      ct.resultado,
      ct.observacao,
      ct.criado_em,
      ct.retorno
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where c.entregador_id = v_entregador_id
  ) t;

  return jsonb_build_object(
    'entregador_id', v_entregador_id,
    'total_ciclos', v_ciclos,
    'evolucao', v_evolucao,
    'contatos', v_contatos
  );
end
$$;

revoke all on function public.historico_completo_entregador(text) from public, anon;
grant execute on function public.historico_completo_entregador(text) to authenticated;

notify pgrst, 'reload schema';
commit;
