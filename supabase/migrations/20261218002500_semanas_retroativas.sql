-- Preenche semanas retroativas (ex.: W40, W41, W42) já gravadas em importacoes_semanais
-- para casos existentes (que antes só aceitavam p_semana >= semana_entrada) e ajusta
-- semana_entrada para a primeira semana real de risco do entregador.
begin;

-- 1) Preenche evolucao_semanal com TODAS as semanas já existentes em importacoes_semanais
--    para cada entregador que tem caso em public.casos (mesmo semanas anteriores à semana_entrada atual)
insert into public.evolucao_semanal(caso_id, semana, prioridade, indicadores)
select
  c.id,
  i.semana,
  i.dados->'colunas'->>5,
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
where not exists (
  select 1 from public.evolucao_semanal e
  where e.caso_id = c.id and e.semana = i.semana
)
on conflict (caso_id, semana) do nothing;

-- 2) Atualiza semana_entrada (e prioridade/motivo de entrada) para a semana mais antiga
--    em que o entregador entrou em risco (prioridade <> 'Monitoramento')
with primeira_risco as (
  select distinct on (e.caso_id)
    e.caso_id,
    e.semana,
    e.prioridade,
    coalesce(nullif(trim(e.indicadores->>'motivo'), ''), '') as motivo
  from public.evolucao_semanal e
  where lower(trim(e.prioridade)) <> 'monitoramento'
  order by e.caso_id, e.semana asc
)
update public.casos c
set
  semana_entrada = p.semana,
  prioridade = p.prioridade,
  motivo = case when p.motivo <> '' then p.motivo else c.motivo end
from primeira_risco p
where p.caso_id = c.id
  and p.semana < c.semana_entrada;

-- 3) Atualiza sincronizar_semana para aceitar semanas retroativas no futuro
create or replace function public.sincronizar_semana(p_semana text, p_linhas jsonb)
returns integer language plpgsql security invoker set search_path = '' as $$
declare total integer;
begin
  if p_semana is null or p_semana !~ '^[0-9]{4}-W(0[1-9]|[1-4][0-9]|5[0-3])$'
     or jsonb_typeof(p_linhas) is distinct from 'array' then
    raise exception 'Semana ou lote inválido';
  end if;
  if jsonb_array_length(p_linhas) not between 1 and 20000 or exists (
    select 1 from jsonb_array_elements(p_linhas) as r(dados)
    where (dados->>'semana') is distinct from p_semana
      or coalesce(trim(dados->>'entregador_id'),'') = ''
      or coalesce(trim(dados->>'praca'),'') = ''
      or jsonb_typeof(dados->'colunas') is distinct from 'array'
      or lower(coalesce(dados->'colunas'->>5,'')) not in ('alta','média','media','reativação','reativacao','monitoramento')
  ) then raise exception 'Confira os dados da semana'; end if;

  perform pg_advisory_xact_lock(171146);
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

  -- Reabre caso encerrado se voltou a piorar em semana futura
  update public.casos c set
    etapa = 'novo',
    aberto = true,
    motivo = coalesce(i.dados->'colunas'->>4, c.motivo),
    praca = coalesce(nullif(i.dados->>'praca', ''), c.praca),
    prioridade_atual = i.dados->'colunas'->>5,
    ultima_semana = p_semana,
    proximo_contato = null,
    visto_em = null
  from public.importacoes_semanais i
  where i.semana = p_semana
    and c.entregador_id = i.entregador_id
    and not c.aberto
    and lower(i.dados->'colunas'->>5) <> 'monitoramento'
    and p_semana > coalesce(c.ultima_semana, c.semana_entrada);

  -- Se subir semana retroativa de risco mais antiga, recua semana_entrada
  update public.casos c set
    semana_entrada = p_semana,
    prioridade = i.dados->'colunas'->>5
  from public.importacoes_semanais i
  where i.semana = p_semana
    and c.entregador_id = i.entregador_id
    and lower(i.dados->'colunas'->>5) <> 'monitoramento'
    and p_semana < c.semana_entrada;

  -- Cria caso novo apenas para entregadores que ainda não possuem card na carteira
  insert into public.casos(id, entregador_id, semana_entrada, praca, motivo, prioridade, dados_origem)
  select 'RET-' || gen_random_uuid()::text, i.entregador_id, p_semana,
    i.dados->>'praca', coalesce(i.dados->'colunas'->>4,''), i.dados->'colunas'->>5,
    jsonb_strip_nulls(jsonb_build_object(
      'NomeDriver', nullif(trim(coalesce(i.dados->>'nome_entregador','')),''),
      'Subpraça Principal', nullif(trim(coalesce(i.dados->'colunas'->>3,'')),''),
      'Celular', nullif(trim(coalesce(i.dados->'colunas'->>9,'')),'')
    ))
  from public.importacoes_semanais i
  where i.semana = p_semana
    and lower(i.dados->'colunas'->>5) <> 'monitoramento'
    and not exists (
      select 1 from public.casos c where c.entregador_id = i.entregador_id
    )
  on conflict do nothing;

  update public.casos c
  set dados_origem = coalesce(c.dados_origem, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
    'NomeDriver', nullif(trim(coalesce(i.dados->>'nome_entregador','')),''),
    'Subpraça Principal', nullif(trim(coalesce(i.dados->'colunas'->>3,'')),''),
    'Celular', nullif(trim(coalesce(i.dados->'colunas'->>9,'')),'')
  ))
  from public.importacoes_semanais i
  where i.semana = p_semana and c.entregador_id = i.entregador_id
    and (
      nullif(trim(coalesce(i.dados->>'nome_entregador','')),'') is not null
      or c.dados_origem is null
    );

  -- Grava evolucao_semanal mesmo para semanas retroativas
  insert into public.evolucao_semanal(caso_id, semana, prioridade, indicadores)
  select c.id, p_semana, i.dados->'colunas'->>5,
    jsonb_build_object('motivo', i.dados->'colunas'->>4, 'horas_online', i.dados->'colunas'->>6,
      'semanas_inativo', i.dados->'colunas'->>8, 'pedidos', i.dados->'colunas'->>10,
      'ofertas', i.dados->'colunas'->>11, 'rejeicao_pct', i.dados->'colunas'->>16)
  from public.importacoes_semanais i
  join public.casos c on c.entregador_id = i.entregador_id
  where i.semana = p_semana
  on conflict (caso_id, semana) do update
    set prioridade = excluded.prioridade, indicadores = excluded.indicadores;

  return total;
end
$$;

grant select, insert, update on public.casos to service_role;
grant select, insert, update on public.evolucao_semanal to service_role;

notify pgrst, 'reload schema';
commit;

-- Conferência: quantos casos ficaram por semana_entrada
select semana_entrada, count(*) as total_casos
from public.casos
group by semana_entrada
order by semana_entrada;
