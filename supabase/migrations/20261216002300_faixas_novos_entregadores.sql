-- Retorna também a última produção registrada no Power BI (coluna "Última produção anterior"
-- ou a semana de produção) para exibir a tag "Rodando · Último dia" nos Novos Entregadores.
begin;

drop function if exists public.status_producao_novos_entregadores(text[]);

create or replace function public.status_producao_novos_entregadores(p_entregador_ids text[])
returns table (
  entregador_id text,
  ultima_semana text,
  prioridade text,
  horas_online text,
  pedidos text,
  ja_rodou boolean,
  ultima_producao text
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
      i.dados->'colunas'->>10 as pedidos,
      nullif(trim(coalesce(i.dados->'colunas'->>23, '')), '') as ultima_prod_col
    from public.importacoes_semanais i
    join alvo a on a.eid = i.entregador_id
    order by i.entregador_id, i.semana desc
  ),
  ultima_com_prod as (
    select distinct on (i.entregador_id)
      i.entregador_id,
      coalesce(nullif(trim(coalesce(i.dados->'colunas'->>23, '')), ''), i.semana) as ultima_producao
    from public.importacoes_semanais i
    join alvo a on a.eid = i.entregador_id
    where
      (case when replace(coalesce(i.dados->'colunas'->>6, ''), ',', '.') ~ '^[0-9]+(\.[0-9]+)?$'
        then replace(i.dados->'colunas'->>6, ',', '.')::numeric > 0 else false end)
      or
      (case when replace(coalesce(i.dados->'colunas'->>10, ''), ',', '.') ~ '^[0-9]+(\.[0-9]+)?$'
        then replace(i.dados->'colunas'->>10, ',', '.')::numeric > 0 else false end)
    order by i.entregador_id, i.semana desc
  )
  select
    u.entregador_id,
    u.ultima_semana,
    u.prioridade,
    u.horas_online,
    u.pedidos,
    (p.entregador_id is not null) as ja_rodou,
    coalesce(p.ultima_producao, u.ultima_prod_col, u.ultima_semana) as ultima_producao
  from ultima u
  left join ultima_com_prod p on p.entregador_id = u.entregador_id;
end
$$;

revoke all on function public.status_producao_novos_entregadores(text[]) from public, anon;
grant execute on function public.status_producao_novos_entregadores(text[]) to authenticated;

notify pgrst, 'reload schema';
commit;
