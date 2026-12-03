-- Garante 1 único caso (card) por entregador (entregador_id):
-- 1. Mescla eventuais casos duplicados existentes no caso original (preservando todo o histórico).
-- 2. Cria índice único em public.casos(entregador_id).
-- 3. Atualiza sincronizar_semana para reabrir o próprio caso original quando o entregador
--    voltar a piorar após encerramento, em vez de criar um segundo card.
begin;

alter table public.casos add column if not exists dados_origem jsonb;

do $$
declare
  v_dup record;
  v_principal record;
  v_ativo record;
  v_outros text[];
  v_destaque boolean;
  v_origem_extra jsonb;
begin
  for v_dup in
    select entregador_id
    from public.casos
    group by entregador_id
    having count(*) > 1
  loop
    -- Mantém o caso original (entrada mais antiga; desempate pelo ID mais antigo/curto)
    select * into v_principal
    from public.casos
    where entregador_id = v_dup.entregador_id
    order by semana_entrada asc, (id ~ '^RET-[0-9]+$') desc, id asc
    limit 1;

    -- Verifica se há algum caso duplicado atualmente aberto
    select * into v_ativo
    from public.casos
    where entregador_id = v_dup.entregador_id
      and id <> v_principal.id
      and aberto
    order by coalesce(ultima_semana, semana_entrada) desc, id desc
    limit 1;

    select array_agg(id) into v_outros
    from public.casos
    where entregador_id = v_dup.entregador_id
      and id <> v_principal.id;

    -- Preserva destaque se estiver ativo em qualquer um dos cards
    select bool_or(coalesce((dados_origem->>'Destaque')::boolean, false))
    into v_destaque
    from public.casos
    where entregador_id = v_dup.entregador_id;

    select coalesce(dados_origem, '{}'::jsonb) into v_origem_extra
    from public.casos
    where entregador_id = v_dup.entregador_id
      and id <> v_principal.id
    order by coalesce(ultima_semana, semana_entrada) desc, id desc
    limit 1;

    -- 1) Mescla evolucao_semanal sem perder nenhuma semana
    insert into public.evolucao_semanal(caso_id, semana, prioridade, indicadores)
    select distinct on (e.semana)
      v_principal.id, e.semana, e.prioridade, e.indicadores
    from public.evolucao_semanal e
    where e.caso_id = any(v_outros)
    order by e.semana, e.caso_id desc
    on conflict (caso_id, semana) do update
      set prioridade = excluded.prioridade,
          indicadores = excluded.indicadores;
    delete from public.evolucao_semanal where caso_id = any(v_outros);

    -- 2) Transfere contatos e atribuições
    update public.contatos set caso_id = v_principal.id where caso_id = any(v_outros);
    update public.atribuicoes set caso_id = v_principal.id where caso_id = any(v_outros);

    -- 3) Transfere lote_itens (evitando conflito na PK composta)
    if to_regclass('public.lote_itens') is not null then
      insert into public.lote_itens(lote_id, caso_id, anterior_id, semana_entrada, ultima_semana, prioridade)
      select distinct on (lote_id)
        lote_id, v_principal.id, anterior_id, semana_entrada, ultima_semana, prioridade
      from public.lote_itens
      where caso_id = any(v_outros)
      on conflict (lote_id, caso_id) do nothing;
      delete from public.lote_itens where caso_id = any(v_outros);
    end if;

    -- 4) Transfere novidade_itens (evitando conflito na PK composta)
    if to_regclass('public.novidade_itens') is not null then
      insert into public.novidade_itens(novidade_id, caso_id)
      select distinct novidade_id, v_principal.id
      from public.novidade_itens
      where caso_id = any(v_outros)
      on conflict (novidade_id, caso_id) do nothing;
      delete from public.novidade_itens where caso_id = any(v_outros);
    end if;

    -- 5) Transfere remocoes_atribuicao se a tabela existir
    if to_regclass('public.remocoes_atribuicao') is not null then
      update public.remocoes_atribuicao set caso_id = v_principal.id where caso_id = any(v_outros);
    end if;

    -- 6) Remove os casos duplicados excedentes (libera índice de 1 aberto por entregador)
    delete from public.casos where id = any(v_outros);

    -- 7) Se havia um caso duplicado aberto, atualiza o card principal para refletir o estado ativo
    if v_ativo.id is not null then
      update public.casos set
        aberto = true,
        etapa = v_ativo.etapa,
        motivo = coalesce(nullif(v_ativo.motivo, ''), motivo),
        praca = coalesce(nullif(v_ativo.praca, ''), praca),
        responsavel_id = coalesce(v_ativo.responsavel_id, responsavel_id),
        proximo_contato = coalesce(v_ativo.proximo_contato, proximo_contato),
        ultima_semana = greatest(coalesce(ultima_semana, semana_entrada), coalesce(v_ativo.ultima_semana, v_ativo.semana_entrada)),
        prioridade_atual = coalesce(v_ativo.prioridade_atual, v_ativo.prioridade, prioridade_atual),
        atribuido_em = coalesce(v_ativo.atribuido_em, atribuido_em),
        visto_em = v_ativo.visto_em,
        dados_origem = coalesce(dados_origem, '{}'::jsonb) || coalesce(v_origem_extra, '{}'::jsonb)
          || case when v_destaque then '{"Destaque": true}'::jsonb else '{}'::jsonb end
      where id = v_principal.id;
    else
      update public.casos set
        dados_origem = coalesce(dados_origem, '{}'::jsonb) || coalesce(v_origem_extra, '{}'::jsonb)
          || case when v_destaque then '{"Destaque": true}'::jsonb else '{}'::jsonb end
      where id = v_principal.id;
    end if;
  end loop;
end
$$;

create unique index if not exists casos_um_por_entregador
  on public.casos (entregador_id);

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

  -- Se o entregador já tem caso encerrado e voltou a piorar em semana futura,
  -- reabre o próprio caso original (preservando todo o histórico e evitando card duplicado).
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

  -- Cria caso novo apenas para entregadores que ainda não possuem card na carteira.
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

  insert into public.evolucao_semanal(caso_id, semana, prioridade, indicadores)
  select c.id, p_semana, i.dados->'colunas'->>5,
    jsonb_build_object('motivo', i.dados->'colunas'->>4, 'horas_online', i.dados->'colunas'->>6,
      'semanas_inativo', i.dados->'colunas'->>8, 'pedidos', i.dados->'colunas'->>10,
      'ofertas', i.dados->'colunas'->>11, 'rejeicao_pct', i.dados->'colunas'->>16)
  from public.importacoes_semanais i
  join public.casos c on c.entregador_id = i.entregador_id
  where i.semana = p_semana
    and c.semana_entrada <= p_semana
    and (c.aberto or c.semana_entrada = p_semana or exists (
      select 1 from public.evolucao_semanal e where e.caso_id = c.id and e.semana = p_semana
    ))
  on conflict (caso_id, semana) do update
    set prioridade = excluded.prioridade, indicadores = excluded.indicadores;

  return total;
end
$$;

grant select, insert, update on public.casos to service_role;
grant select, insert, update on public.evolucao_semanal to service_role;

notify pgrst, 'reload schema';
commit;
