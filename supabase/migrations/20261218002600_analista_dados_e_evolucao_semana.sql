-- 1. Novo papel 'analista_dados' (mesmas permissões de supervisor, sem aparecer nos dashboards de operação)
-- 2. Evolução da base no painel_atendimentos acompanhando a semana selecionada (comparando com a semana anterior)
begin;

alter table public.colaboradores drop constraint if exists colaboradores_papel_check;
alter table public.colaboradores add constraint colaboradores_papel_check
  check (papel in ('supervisor', 'colaborador', 'analista_dados'));

create or replace function public.e_supervisor()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.colaboradores
    where id = auth.uid() and papel in ('supervisor', 'analista_dados')
  )
$$;
revoke all on function public.e_supervisor() from public, anon;
grant execute on function public.e_supervisor() to authenticated;

drop policy if exists acesso_carteira on public.casos;
create policy acesso_carteira on public.casos
  for select to authenticated using (
    responsavel_id = (select auth.uid()) or (select public.e_supervisor())
  );

drop policy if exists acesso_atribuicoes on public.atribuicoes;
create policy acesso_atribuicoes on public.atribuicoes
  for select to authenticated using ((select public.e_supervisor()));

create or replace function public.alterar_papel_colaborador(p_id uuid, p_papel text, p_papel_atual text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.e_supervisor() then
    raise exception 'Alteração reservada a supervisores';
  end if;
  if p_id is null or p_id = auth.uid() then
    raise exception 'Seu próprio papel deve ser alterado por outro supervisor';
  end if;
  if p_papel is null or p_papel not in ('colaborador', 'supervisor', 'analista_dados') then
    raise exception 'Papel inválido';
  end if;

  perform pg_advisory_xact_lock(421704);
  if not public.e_supervisor() then
    raise exception 'Sua permissão de supervisão foi alterada';
  end if;
  update public.colaboradores set papel = p_papel
    where id = p_id and papel = p_papel_atual and papel <> p_papel;
  if not found then
    raise exception 'O papel mudou. Atualize a lista e revise a alteração.';
  end if;
end
$$;

revoke all on function public.alterar_papel_colaborador(uuid, text, text) from public, anon;
grant execute on function public.alterar_papel_colaborador(uuid, text, text) to authenticated;

create or replace function public.painel_atendimentos(
  p_semana date,
  p_autor uuid default null,
  p_praca text default null,
  p_prioridade text default null
)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  inicio timestamptz;
  fim timestamptz;
  inicio_ant timestamptz;
  semana_iso text;
  sem_atual text;
  sem_ant text;
begin
  if not public.e_supervisor() then raise exception 'Acesso reservado à supervisão'; end if;
  if p_semana is null or extract(isodow from p_semana) <> 1 then
    raise exception 'Selecione a segunda-feira da semana';
  end if;
  inicio = p_semana::timestamp at time zone 'America/Sao_Paulo';
  fim = (p_semana + 7)::timestamp at time zone 'America/Sao_Paulo';
  inicio_ant = (p_semana - 7)::timestamp at time zone 'America/Sao_Paulo';

  -- Compara a semana selecionada (ou a última disponível até ela) com a semana imediatamente anterior
  semana_iso = to_char(p_semana + 3, 'IYYY-"W"IW');
  select s.semana into sem_atual from (
    select distinct semana from public.evolucao_semanal
    where semana <= semana_iso
    order by semana desc limit 1
  ) s;
  select s.semana into sem_ant from (
    select distinct semana from public.evolucao_semanal
    where sem_atual is not null and semana < sem_atual
    order by semana desc limit 1
  ) s;

  return (with equipe as (
    select id, nome, papel from public.colaboradores
    where papel <> 'analista_dados'
      and (p_autor is null or id = p_autor)
  ), recorte as (
    select id, responsavel_id, aberto, proximo_contato, atribuido_em, motivo, praca, etapa,
      semana_entrada, prioridade, prioridade_atual, visto_em,
      dados_origem->>'NomeDriver' as nome_entregador
    from public.casos where (p_praca is null or praca ilike '%' || p_praca || '%')
      and (p_prioridade is null or translate(lower(coalesce(prioridade_atual, prioridade)), 'éãç', 'eac') = p_prioridade)
  ), contatos as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio and t.criado_em < fim
      and (p_autor is null or t.autor_id = p_autor)
  ), contatos_ant as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio_ant and t.criado_em < inicio
      and (p_autor is null or t.autor_id = p_autor)
  ), recebidos as (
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
  ), fila as (
    select c.*, case when c.proximo_contato < (now() at time zone 'America/Sao_Paulo')::date then 'Vencido'
      when c.proximo_contato = (now() at time zone 'America/Sao_Paulo')::date then 'Hoje'
      else 'Sem tentativa' end as situacao
    from recorte c where c.aberto and c.responsavel_id is not null
      and (c.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date
        or not exists(select 1 from public.contatos t
          where t.caso_id = c.id and t.autor_id = c.responsavel_id
            and (c.atribuido_em is null or t.criado_em >= c.atribuido_em)))
  ), base_comp as (
    select
      c.id,
      c.responsavel_id,
      (not (sh_ant > 0 or ped_ant > 0) and (sh_at > 0 or ped_at > 0)) as voltou_rodar,
      (p_at = 4 and p_ant < 4) as virou_monitoramento,
      ((sh_at > 0 or ped_at > 0) and ((p_at > p_ant) or (p_at = p_ant and (sh_at > sh_ant or (sh_at = sh_ant and ped_at > ped_ant))))) as melhorou,
      (p_at < 4 and ((p_at < p_ant) or (p_at = p_ant and (sh_at < sh_ant or (sh_at = sh_ant and ped_at < ped_ant))))) as piorou,
      exists(select 1 from public.contatos t where t.caso_id = c.id) as teve_contato
    from recorte c
    join public.evolucao_semanal ea on ea.caso_id = c.id and ea.semana = sem_atual
    join public.evolucao_semanal ep on ep.caso_id = c.id and ep.semana = sem_ant
    cross join lateral (
      select
        case when nullif(trim(replace(coalesce(ea.indicadores->>'horas_online', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ea.indicadores->>'horas_online', ',', '.'))::numeric else 0 end as sh_at,
        case when nullif(trim(replace(coalesce(ep.indicadores->>'horas_online', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ep.indicadores->>'horas_online', ',', '.'))::numeric else 0 end as sh_ant,
        case when nullif(trim(replace(coalesce(ea.indicadores->>'pedidos', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ea.indicadores->>'pedidos', ',', '.'))::numeric else 0 end as ped_at,
        case when nullif(trim(replace(coalesce(ep.indicadores->>'pedidos', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ep.indicadores->>'pedidos', ',', '.'))::numeric else 0 end as ped_ant,
        case translate(lower(coalesce(ea.prioridade, '')), 'éãç', 'eac')
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_at,
        case translate(lower(coalesce(ep.prioridade, '')), 'éãç', 'eac')
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_ant
    ) m
    where sem_atual is not null and sem_ant is not null
      and (p_autor is null or c.responsavel_id = p_autor or exists(select 1 from public.contatos t where t.caso_id = c.id and t.autor_id = p_autor))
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
      'voltaram_a_rodar', (select count(*) from base_comp b where b.voltou_rodar and b.responsavel_id = e.id),
      'melhoraram', (select count(*) from base_comp b where b.melhorou and b.responsavel_id = e.id),
      'resultados', coalesce((select jsonb_object_agg(resultado, total) from
        (select resultado, count(*) total from contatos where autor_id = e.id group by resultado) r), '{}'::jsonb)
    ) order by e.nome, e.id) from equipe e), '[]'::jsonb),
    'resumo_semana', jsonb_build_object(
      'atendidos', (select count(distinct caso_id) from contatos),
      'atendidos_anterior', (select count(distinct caso_id) from contatos_ant),
      'tentativas', (select count(*) from contatos),
      'tentativas_anterior', (select count(*) from contatos_ant),
      'responderam', (select count(*) from contatos where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')),
      'declararam_retorno', (select count(*) from contatos where resultado = 'Retornou à operação'),
      'resultados', coalesce((select jsonb_object_agg(resultado, total) from
        (select resultado, count(*) total from contatos group by resultado) r), '{}'::jsonb)
    ),
    'comparativo_base', jsonb_build_object(
      'disponivel', (sem_atual is not null and sem_ant is not null),
      'semana_atual', sem_atual,
      'semana_anterior', sem_ant,
      'comparados', (select count(*) from base_comp),
      'voltaram_a_rodar', (select count(*) from base_comp where voltou_rodar),
      'voltaram_atendidos', (select count(*) from base_comp where voltou_rodar and teve_contato),
      'foram_monitoramento', (select count(*) from base_comp where virou_monitoramento),
      'melhoraram', (select count(*) from base_comp where melhorou),
      'pioraram', (select count(*) from base_comp where piorou)
    ),
    'fila', coalesce((select jsonb_agg(jsonb_build_object(
      'id', f.id, 'praca', f.praca, 'motivo', f.motivo, 'etapa', f.etapa, 'aberto', f.aberto,
      'responsavel_id', f.responsavel_id, 'responsavel', col.nome, 'semana_entrada', f.semana_entrada,
      'prioridade', f.prioridade, 'proximo_contato', f.proximo_contato, 'situacao', f.situacao,
      'nome_entregador', f.nome_entregador
    ) order by case f.situacao when 'Vencido' then 1 when 'Hoje' then 2 else 3 end, f.proximo_contato nulls last, f.id)
    from (select * from fila order by case situacao when 'Vencido' then 1 when 'Hoje' then 2 else 3 end, proximo_contato nulls last, id limit 20) f
    join public.colaboradores col on col.id = f.responsavel_id), '[]'::jsonb)
  ));
end
$$;

revoke all on function public.painel_atendimentos(date, uuid, text, text) from public, anon;
grant execute on function public.painel_atendimentos(date, uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
