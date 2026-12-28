-- Correções P0/P1 da Auditoria Completa (Neon + Helium Tribunal):
-- 1. Elimina overload PGRST203 e restaura campos JSON de chamados_da_semana.
-- 2. Elimina overload PGRST203 de atualizar_demanda_admin + revoke/grant + alinha limites (180/3000).
-- 3. Garante colunas removida_em/lote_removido_em em public.novidades.
-- 4. Exige ativo = true nas RPCs SECURITY DEFINER de novos_entregadores (quando o módulo existir).
-- 5. Hardening em reativar_colaborador, desativar_colaborador (TOCTOU + lider_id), remover_lote_do_historico e equipes.gerir.
-- 6. Corrige vazamento de colaboradores em supervisor_le_equipe (respeita escopo 'equipe').
-- 7. Filtra fila por p_autor + entregador_id em painel_atendimentos; inclui nome_entregador/entregador_id em meu_dia().
-- 8. Otimiza RPCs analíticas (colegas_equipe_ids()), RLS acesso_evolucao/acesso_contatos e cria índices de escala.
begin;

-- ============================================================================
-- 1. Garante colunas opcionais de novidades e lotes_distribuicao usadas por remover_lote_do_historico
-- ============================================================================
do $$
begin
  if to_regclass('public.novidades') is not null then
    alter table public.novidades
      add column if not exists removida_em timestamptz,
      add column if not exists lote_removido_em timestamptz;
  end if;
  if to_regclass('public.lotes_distribuicao') is not null then
    alter table public.lotes_distribuicao
      add column if not exists removido_do_historico_em timestamptz,
      add column if not exists removido_do_historico_por uuid references public.colaboradores(id);
  end if;
end
$$;

-- ============================================================================
-- 2. Índices de performance + short-circuit RLS em evolucao_semanal / contatos
-- ============================================================================
create index if not exists evolucao_semanal_semana_caso_idx
  on public.evolucao_semanal (semana, caso_id);

create index if not exists contatos_criado_autor_idx
  on public.contatos (criado_em desc, autor_id);

drop policy if exists acesso_evolucao on public.evolucao_semanal;
create policy acesso_evolucao on public.evolucao_semanal
  for select to authenticated using (
    (select public.e_supervisor())
    or exists (select 1 from public.casos where casos.id = caso_id)
  );

drop policy if exists acesso_contatos on public.contatos;
create policy acesso_contatos on public.contatos
  for select to authenticated using (
    (select public.e_supervisor())
    or exists (select 1 from public.casos where casos.id = caso_id)
  );

-- Corrige supervisor_le_equipe para não expor todos os colaboradores a cargos de escopo 'equipe'
drop policy if exists supervisor_le_equipe on public.colaboradores;
create policy supervisor_le_equipe on public.colaboradores
  for select to authenticated using (
    (select public.e_supervisor())
    or (select public.tem_permissao('acessos.aprovar'))
    or (select public.tem_permissao('acessos.gerir_papeis'))
    or (select public.tem_permissao('acessos.desativar_reativar'))
    or (
      (
        (select public.pode_ver_minha_equipe())
        or (select public.tem_permissao('distribuicao.ver'))
        or (select public.tem_permissao('dashboard.equipe'))
        or (select public.tem_permissao('lotes.ver'))
      )
      and id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
    )
  );

-- ============================================================================
-- 3. chamados_da_semana: remove overload antigo (6 params) e restaura contrato JSON completo
-- ============================================================================
drop function if exists public.chamados_da_semana(date, uuid, text, text, text, integer);
drop function if exists public.chamados_da_semana(date, uuid, text, text, text, integer, integer);

create or replace function public.chamados_da_semana(
  p_semana date,
  p_autor uuid default null,
  p_origem text default 'todos',
  p_topico text default null,
  p_busca text default null,
  p_pagina integer default 0,
  p_limite integer default 20
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_pode_equipe boolean;
  v_colegas uuid[];
  v_autor uuid;
  v_segunda date;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_busca text;
  v_lim integer;
  v_off integer;
  v_pag integer;
  v_total integer;
  v_itens jsonb;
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

  v_segunda := date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_inicio := (v_segunda::timestamp at time zone 'America/Sao_Paulo');
  v_fim := v_inicio + interval '7 days';
  v_busca := lower(nullif(trim(coalesce(p_busca, '')), ''));
  v_lim := greatest(1, least(coalesce(p_limite, 20), 50));
  v_pag := greatest(0, coalesce(p_pagina, 0));
  v_off := v_pag * v_lim;

  with filtrados as (
    select
      'retencao'::text as origem,
      ct.id::text as evento_id,
      ct.caso_id as registro_id,
      c.entregador_id,
      coalesce(nullif(c.dados_origem->>'NomeDriver', ''), c.entregador_id) as nome,
      c.praca,
      c.etapa,
      c.aberto,
      c.responsavel_id,
      c.semana_entrada,
      c.motivo,
      c.prioridade,
      c.proximo_contato,
      ct.autor_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      'contato'::text as tipo,
      ct.canal,
      ct.resultado,
      public.classificar_topico(ct.topico, ct.resultado, ct.observacao) as topico,
      ct.observacao,
      ct.criado_em
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where ct.criado_em >= v_inicio and ct.criado_em < v_fim
      and coalesce(p_origem, 'todos') in ('todos', 'retencao')
      and (
        (v_autor is not null and ct.autor_id = v_autor)
        or (v_autor is null and (v_escopo = 'todos' or ct.autor_id = any(v_colegas)))
      )
      and (nullif(trim(coalesce(p_topico, '')), '') is null or public.classificar_topico(ct.topico, ct.resultado, ct.observacao) = trim(p_topico))
      and (v_busca is null
        or lower(coalesce(c.dados_origem->>'NomeDriver', '')) like '%' || v_busca || '%'
        or lower(c.entregador_id) like '%' || v_busca || '%'
        or lower(c.id) like '%' || v_busca || '%'
        or lower(coalesce(ct.observacao, '')) like '%' || v_busca || '%'
        or lower(coalesce(col.nome, '')) like '%' || v_busca || '%')
  )
  select
    (select count(*)::int from filtrados),
    coalesce((
      select jsonb_agg(row_to_json(pg) order by pg.criado_em desc, pg.evento_id desc)
      from (select * from filtrados order by criado_em desc, evento_id desc limit v_lim offset v_off) pg
    ), '[]'::jsonb)
  into v_total, v_itens;

  return jsonb_build_object(
    'total', coalesce(v_total, 0),
    'pagina', v_pag,
    'limite', v_lim,
    'itens', coalesce(v_itens, '[]'::jsonb)
  );
end
$$;

revoke all on function public.chamados_da_semana(date, uuid, text, text, text, integer, integer) from public, anon;
grant execute on function public.chamados_da_semana(date, uuid, text, text, text, integer, integer) to authenticated;

-- ============================================================================
-- 4. demandas_admin: elimina overload de 8 params, restaura 10 params + revoke/grant + limites 180/3000
-- ============================================================================
drop function if exists public.atualizar_demanda_admin(uuid, text, text, text, text, date, uuid, text);

do $$
begin
  if to_regclass('public.demandas_admin') is not null then
    execute $fn$
      create or replace function public.criar_demanda_admin(
        p_titulo text,
        p_descricao text default '',
        p_prioridade text default 'media',
        p_prazo date default null,
        p_colaborador_id uuid default null,
        p_praca text default null
      )
      returns uuid language plpgsql security definer set search_path = '' as $body$
      declare v_id uuid;
      begin
        if not public.tem_permissao('demandas.gerir') then
          raise exception 'Acesso reservado a quem gerencia demandas';
        end if;
        if nullif(trim(coalesce(p_titulo, '')), '') is null or length(trim(p_titulo)) > 180 then
          raise exception 'Informe um título de até 180 caracteres';
        end if;
        if p_prioridade not in ('alta', 'media', 'baixa') then
          raise exception 'Prioridade inválida';
        end if;
        if length(coalesce(p_descricao, '')) > 3000 then
          raise exception 'Descrição muito longa';
        end if;
        insert into public.demandas_admin(titulo, descricao, prioridade, prazo, colaborador_id, praca, criado_por)
        values (
          trim(p_titulo),
          nullif(trim(coalesce(p_descricao, '')), ''),
          p_prioridade,
          p_prazo,
          p_colaborador_id,
          nullif(trim(coalesce(p_praca, '')), ''),
          auth.uid()
        )
        returning id into v_id;
        return v_id;
      end $body$;

      create or replace function public.atualizar_demanda_admin(
        p_id uuid,
        p_status text default null,
        p_titulo text default null,
        p_descricao text default null,
        p_prioridade text default null,
        p_prazo date default null,
        p_limpar_prazo boolean default false,
        p_colaborador_id uuid default null,
        p_limpar_colaborador boolean default false,
        p_praca text default null
      )
      returns void language plpgsql security definer set search_path = '' as $body$
      begin
        if not public.tem_permissao('demandas.gerir') then
          raise exception 'Acesso reservado a quem gerencia demandas';
        end if;
        if p_status is not null and p_status not in ('a_fazer', 'em_andamento', 'concluido') then
          raise exception 'Status inválido';
        end if;
        if p_prioridade is not null and p_prioridade not in ('alta', 'media', 'baixa') then
          raise exception 'Prioridade inválida';
        end if;
        if p_titulo is not null and length(trim(p_titulo)) > 180 then
          raise exception 'Informe um título de até 180 caracteres';
        end if;
        if length(coalesce(p_descricao, '')) > 3000 then
          raise exception 'Descrição muito longa';
        end if;
        update public.demandas_admin set
          status = coalesce(p_status, status),
          titulo = case when p_titulo is not null and nullif(trim(p_titulo), '') is not null then trim(p_titulo) else titulo end,
          descricao = case when p_descricao is not null then nullif(trim(p_descricao), '') else descricao end,
          prioridade = coalesce(p_prioridade, prioridade),
          prazo = case when p_limpar_prazo then null when p_prazo is not null then p_prazo else prazo end,
          colaborador_id = case when p_limpar_colaborador then null when p_colaborador_id is not null then p_colaborador_id else colaborador_id end,
          praca = case when p_praca is not null then nullif(trim(p_praca), '') else praca end,
          concluido_em = case
            when p_status = 'concluido' then coalesce(concluido_em, now())
            when p_status in ('a_fazer', 'em_andamento') then null
            else concluido_em
          end,
          atualizado_em = now()
        where id = p_id;
        if not found then
          raise exception 'Demanda não encontrada';
        end if;
      end $body$;

      create or replace function public.excluir_demanda_admin(p_id uuid)
      returns void language plpgsql security definer set search_path = '' as $body$
      begin
        if not public.tem_permissao('demandas.gerir') then
          raise exception 'Acesso reservado a quem gerencia demandas';
        end if;
        delete from public.demandas_admin where id = p_id;
        if not found then
          raise exception 'Demanda não encontrada';
        end if;
      end $body$;
    $fn$;

    revoke all on function
      public.criar_demanda_admin(text, text, text, date, uuid, text),
      public.atualizar_demanda_admin(uuid, text, text, text, text, date, boolean, uuid, boolean, text),
      public.excluir_demanda_admin(uuid)
    from public, anon;

    grant execute on function
      public.criar_demanda_admin(text, text, text, date, uuid, text),
      public.atualizar_demanda_admin(uuid, text, text, text, text, date, boolean, uuid, boolean, text),
      public.excluir_demanda_admin(uuid)
    to authenticated;
  end if;
end
$$;

-- ============================================================================
-- 5. Hardening em reativar_colaborador, desativar_colaborador (TOCTOU + lider_id) e remover_lote_do_historico
-- ============================================================================
create or replace function public.desativar_colaborador(
  p_id uuid,
  p_liberar_casos boolean default true
)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_liberados integer := 0;
  v_alvo_admin boolean;
begin
  if not public.tem_permissao('acessos.desativar_reativar') then
    raise exception 'Remoção reservada a quem gerencia contas';
  end if;
  if p_id is null or p_id = auth.uid() then
    raise exception 'Você não pode remover sua própria conta';
  end if;

  perform pg_advisory_xact_lock(421704);
  if not public.tem_permissao('acessos.desativar_reativar') then
    raise exception 'Sua permissão foi alterada';
  end if;

  select exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = p_id and cp.permissao_chave = 'rbac.admin'
  ) into v_alvo_admin;

  if v_alvo_admin and not public.e_admin_geral() then
    raise exception 'Somente o Administrador Geral pode remover outro Administrador Geral';
  end if;

  update public.colaboradores
  set ativo = false, desativado_em = now()
  where id = p_id and ativo;

  if not found then
    raise exception 'Colaborador não encontrado ou já removido';
  end if;

  if v_alvo_admin and not exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.ativo and cp.permissao_chave = 'rbac.admin'
  ) then
    raise exception 'O sistema precisa manter pelo menos 1 Administrador Geral ativo';
  end if;

  -- Remove liderança fantasma e vínculo de equipe ativa
  update public.equipes set lider_id = null, atualizado_em = now() where lider_id = p_id;
  delete from public.equipe_membros where colaborador_id = p_id;

  if coalesce(p_liberar_casos, true) then
    if to_regclass('public.remocoes_atribuicao') is not null then
      insert into public.remocoes_atribuicao(caso_id, responsavel_anterior_id, supervisor_id)
      select id, p_id, auth.uid()
      from public.casos
      where responsavel_id = p_id and aberto;
    end if;

    update public.casos
    set responsavel_id = null, atribuido_em = null, visto_em = null
    where responsavel_id = p_id and aberto;
    get diagnostics v_liberados = row_count;
  end if;

  return v_liberados;
end
$$;

create or replace function public.reativar_colaborador(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_alvo_admin boolean;
begin
  if not public.tem_permissao('acessos.desativar_reativar') then
    raise exception 'Reativação reservada a quem gerencia contas';
  end if;

  perform pg_advisory_xact_lock(421704);
  if not public.tem_permissao('acessos.desativar_reativar') then
    raise exception 'Sua permissão foi alterada';
  end if;

  select exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = p_id and cp.permissao_chave = 'rbac.admin'
  ) into v_alvo_admin;

  if v_alvo_admin and not public.e_admin_geral() then
    raise exception 'Somente o Administrador Geral pode reativar um Administrador Geral';
  end if;

  update public.colaboradores
  set ativo = true, desativado_em = null
  where id = p_id and not ativo;

  if not found then
    raise exception 'Conta não encontrada ou já está ativa';
  end if;
end
$$;

create or replace function public.remover_lote_do_historico(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_resp uuid;
  v_escopo text;
begin
  if not public.tem_permissao('lotes.remover_historico') then
    raise exception 'Ação reservada a cargos com permissão para remover lotes do histórico';
  end if;
  v_escopo := public.escopo_usuario();
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não possui escopo para remover lotes do histórico';
  end if;
  select responsavel_id into v_resp from public.lotes_distribuicao where id = p_id;
  if not found then
    raise exception 'Lote não encontrado';
  end if;
  if v_escopo = 'equipe' and not (v_resp = any(coalesce(public.colegas_equipe_ids(), array[]::uuid[]))) then
    raise exception 'Você só pode remover lotes da sua equipe';
  end if;

  update public.lotes_distribuicao
    set removido_do_historico_em = now(), removido_do_historico_por = auth.uid()
    where id = p_id and removido_do_historico_em is null;

  update public.novidades
    set lote_removido_em = now(),
        atualizado_em = clock_timestamp(),
        lida_em = null,
        removida_em = null
    where lote_id = p_id;
end
$$;

-- ============================================================================
-- 6. Hardening em equipes.gerir (protege admin_geral e escopo 'equipe') + filtra l.ativo
-- ============================================================================
create or replace function public.salvar_equipe(
  p_id uuid,
  p_nome text,
  p_descricao text default '',
  p_lider_id uuid default null,
  p_membros uuid[] default array[]::uuid[]
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_nome text;
  v_membros uuid[];
  v_admin boolean;
  v_escopo text;
begin
  if not public.tem_permissao('equipes.gerir') then
    raise exception 'Acesso reservado a quem pode gerenciar equipes';
  end if;
  v_admin := public.e_admin_geral();
  v_escopo := public.escopo_usuario();

  if not v_admin and v_escopo <> 'todos' then
    raise exception 'Gerenciar equipes requer escopo Todos ou perfil Administrador Geral';
  end if;

  v_nome := trim(coalesce(p_nome, ''));
  if length(v_nome) not between 2 and 80 then
    raise exception 'Informe um nome de equipe entre 2 e 80 caracteres.';
  end if;

  if p_lider_id is not null and not exists (
    select 1 from public.colaboradores where id = p_lider_id and ativo
  ) then
    raise exception 'Selecione um líder ativo válido.';
  end if;

  select coalesce(array_agg(distinct x), array[]::uuid[])
  into v_membros
  from (
    select c.id as x
    from public.colaboradores c
    where c.ativo and (c.id = any(coalesce(p_membros, array[]::uuid[])) or c.id = p_lider_id)
  ) t;

  if not v_admin and cardinality(v_membros) > 0 and exists (
    select 1
    from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = any(v_membros)
      and cp.permissao_chave = 'rbac.admin'
      and not exists (
        select 1 from public.equipe_membros em
        where em.colaborador_id = c.id and em.equipe_id = p_id
      )
  ) then
    raise exception 'Somente o Administrador Geral pode mover ou vincular contas Administrador Geral entre equipes.';
  end if;

  if p_id is null then
    insert into public.equipes (nome, descricao, lider_id, atualizado_em)
    values (v_nome, left(trim(coalesce(p_descricao, '')), 240), p_lider_id, now())
    returning id into v_id;
  else
    update public.equipes
    set nome = v_nome,
        descricao = left(trim(coalesce(p_descricao, '')), 240),
        lider_id = p_lider_id,
        atualizado_em = now()
    where id = p_id
    returning id into v_id;
    if not found then
      raise exception 'Equipe não encontrada.';
    end if;
  end if;

  if cardinality(v_membros) > 0 then
    update public.equipes
    set lider_id = null, atualizado_em = now()
    where id <> v_id and lider_id = any(v_membros);
  end if;

  delete from public.equipe_membros
  where equipe_id = v_id and not (colaborador_id = any(v_membros));

  if cardinality(v_membros) > 0 then
    insert into public.equipe_membros (colaborador_id, equipe_id, adicionado_em)
    select unnest(v_membros), v_id, now()
    on conflict (colaborador_id) do update set
      equipe_id = excluded.equipe_id,
      adicionado_em = now()
    where equipe_membros.equipe_id is distinct from excluded.equipe_id;
  end if;

  return v_id;
exception when unique_violation then
  raise exception 'Já existe uma equipe com este nome.';
end
$$;

create or replace function public.excluir_equipe(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.tem_permissao('equipes.gerir') then
    raise exception 'Acesso reservado a quem pode gerenciar equipes';
  end if;
  if not public.e_admin_geral() and public.escopo_usuario() <> 'todos' then
    raise exception 'Excluir equipes requer escopo Todos ou perfil Administrador Geral';
  end if;
  delete from public.equipes where id = p_id;
  if not found then
    raise exception 'Equipe não encontrada.';
  end if;
end
$$;

create or replace function public.definir_equipe_colaborador(p_colaborador_id uuid, p_equipe_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_admin boolean;
  v_alvo_admin boolean;
begin
  if not public.tem_permissao('equipes.gerir') then
    raise exception 'Acesso reservado a quem pode gerenciar equipes';
  end if;
  v_admin := public.e_admin_geral();
  if not v_admin and public.escopo_usuario() <> 'todos' then
    raise exception 'Mover colaboradores de equipe requer escopo Todos ou perfil Administrador Geral';
  end if;
  if not exists (select 1 from public.colaboradores where id = p_colaborador_id and ativo) then
    raise exception 'Colaborador ativo não encontrado.';
  end if;

  select exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = p_colaborador_id and cp.permissao_chave = 'rbac.admin'
  ) into v_alvo_admin;
  if v_alvo_admin and not v_admin then
    raise exception 'Somente o Administrador Geral pode alterar a equipe de outro Administrador Geral.';
  end if;

  update public.equipes
  set lider_id = null, atualizado_em = now()
  where lider_id = p_colaborador_id and (p_equipe_id is null or id <> p_equipe_id);

  if p_equipe_id is null then
    delete from public.equipe_membros where colaborador_id = p_colaborador_id;
  else
    if not exists (select 1 from public.equipes where id = p_equipe_id) then
      raise exception 'Equipe não encontrada.';
    end if;
    insert into public.equipe_membros (colaborador_id, equipe_id, adicionado_em)
    values (p_colaborador_id, p_equipe_id, now())
    on conflict (colaborador_id) do update set
      equipe_id = excluded.equipe_id,
      adicionado_em = now();
  end if;
end
$$;

-- ============================================================================
-- 7. meu_dia() com entregador_id + nome_entregador, e painel_atendimentos / resumo_semanal_insights otimizados
-- ============================================================================
create or replace function public.meu_dia(p_pagina integer default 0)
returns jsonb language sql stable security invoker set search_path = '' as $$
  with dia as (select (now() at time zone 'America/Sao_Paulo')::date as hoje),
  fila as (
    select c.*, case when c.proximo_contato < dia.hoje then 1
      when c.proximo_contato = dia.hoje then 2 else 3 end as ordem
    from public.casos c cross join dia
    where c.aberto and c.responsavel_id = (select auth.uid())
      and (c.proximo_contato <= dia.hoje or
        (c.proximo_contato is null and not exists (
          select 1 from public.contatos t where t.caso_id = c.id and t.autor_id = (select auth.uid())
            and (c.atribuido_em is null or t.criado_em >= c.atribuido_em)
        )))
  ), pagina as (
    select id, entregador_id, dados_origem->>'NomeDriver' as nome_entregador,
      motivo, praca, prioridade, prioridade_atual, semana_entrada, proximo_contato,
      responsavel_id, atribuido_em, visto_em, aberto, etapa, ordem
    from fila order by ordem, proximo_contato, atribuido_em nulls first, id
    limit 10 offset (greatest(0, least(p_pagina, 100000)) * 10)
  )
  select jsonb_build_object(
    'vencidos', (select count(*) from fila where ordem = 1),
    'hoje', (select count(*) from fila where ordem = 2),
    'primeiros', (select count(*) from fila where ordem = 3),
    'casos', coalesce((select jsonb_agg(p order by p.ordem, p.proximo_contato, p.atribuido_em nulls first, p.id) from pagina p), '[]'::jsonb));
$$;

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
  sem_atual text;
  sem_ant text;
  v_escopo text;
  v_colegas uuid[];
  v_ver_livre boolean;
  v_prio_norm text;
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
  v_prio_norm := nullif(translate(lower(trim(coalesce(p_prioridade, ''))), 'éãç', 'eac'), '');

  inicio = p_semana::timestamp at time zone 'America/Sao_Paulo';
  fim = (p_semana + 7)::timestamp at time zone 'America/Sao_Paulo';
  inicio_ant = (p_semana - 7)::timestamp at time zone 'America/Sao_Paulo';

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
    select c.id, c.nome, c.papel from public.colaboradores c
    where c.ativo
      and not exists (
        select 1 from public.cargo_permissoes cp
        where cp.cargo_codigo = c.papel and cp.permissao_chave = 'dashboard.ocultar_da_equipe'
      )
      and (v_escopo = 'todos' or c.id = any(v_colegas))
      and (p_autor is null or c.id = p_autor)
  ), recorte as (
    select id, entregador_id, responsavel_id, aberto, proximo_contato, atribuido_em, motivo, praca, etapa,
      semana_entrada, prioridade, prioridade_atual, visto_em,
      dados_origem->>'NomeDriver' as nome_entregador
    from public.casos
    where (p_praca is null or praca ilike '%' || p_praca || '%')
      and (v_prio_norm is null or translate(lower(coalesce(prioridade_atual, prioridade)), 'éãç', 'eac') = v_prio_norm)
      and (v_escopo = 'todos' or responsavel_id = any(v_colegas) or (responsavel_id is null and v_ver_livre))
  ), contatos as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio and t.criado_em < fim
      and (v_escopo = 'todos' or t.autor_id = any(v_colegas))
      and (p_autor is null or t.autor_id = p_autor)
  ), contatos_ant as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio_ant and t.criado_em < inicio
      and (v_escopo = 'todos' or t.autor_id = any(v_colegas))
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
      and (v_escopo = 'todos' or a.responsavel_id = any(v_colegas))
  ), fila as (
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
        case when nullif(trim(coalesce(ea.indicadores->>'horas_online', '')), '') is not null
          and (case when position(',' in ea.indicadores->>'horas_online') > 0 then replace(replace(trim(ea.indicadores->>'horas_online'), '.', ''), ',', '.') else trim(ea.indicadores->>'horas_online') end) ~ '^[0-9]+(\.[0-9]+)?$'
          then (case when position(',' in ea.indicadores->>'horas_online') > 0 then replace(replace(trim(ea.indicadores->>'horas_online'), '.', ''), ',', '.') else trim(ea.indicadores->>'horas_online') end)::numeric else 0 end as sh_at,
        case when nullif(trim(coalesce(ep.indicadores->>'horas_online', '')), '') is not null
          and (case when position(',' in ep.indicadores->>'horas_online') > 0 then replace(replace(trim(ep.indicadores->>'horas_online'), '.', ''), ',', '.') else trim(ep.indicadores->>'horas_online') end) ~ '^[0-9]+(\.[0-9]+)?$'
          then (case when position(',' in ep.indicadores->>'horas_online') > 0 then replace(replace(trim(ep.indicadores->>'horas_online'), '.', ''), ',', '.') else trim(ep.indicadores->>'horas_online') end)::numeric else 0 end as sh_ant,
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
  p_autor uuid default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_pode_equipe boolean;
  v_colegas uuid[];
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
      and (
        (v_autor is not null and ct.autor_id = v_autor)
        or (v_autor is null and (v_escopo = 'todos' or ct.autor_id = any(v_colegas)))
      )
  ),
  anteriores as (
    select
      (select count(distinct ct.caso_id)::int
       from public.contatos ct
       where ct.criado_em >= v_inicio_ant and ct.criado_em < v_inicio
         and (
           (v_autor is not null and ct.autor_id = v_autor)
           or (v_autor is null and (v_escopo = 'todos' or ct.autor_id = any(v_colegas)))
         )) as retencao_anterior
  ),
  resumo_calc as (
    select
      count(distinct registro_id)::int as retencao_entregadores,
      count(*)::int as retencao_contatos,
      count(*)::int as total_contatos,
      count(*) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as responderam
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
      'total_contatos', r.total_contatos, 'responderam', r.responderam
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
    'por_colaborador', v_por_colaborador, 'por_dia', v_por_dia, 'resultados', v_resultados
  );
end
$$;

-- ============================================================================
-- 8. Exige ativo = true nas RPCs SECURITY DEFINER de novos_entregadores (se existirem)
-- ============================================================================
do $$
begin
  if to_regclass('public.novos_entregadores') is not null then
    execute $fn$
      create or replace function public.verificar_novo_entregador(p_id text, p_observacao text default null)
      returns void language plpgsql security definer set search_path = '' as $body$
      declare v_nome text; v_etapa text;
      begin
        select nome into v_nome from public.colaboradores where id = auth.uid() and ativo;
        if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;
        if length(coalesce(p_observacao, '')) > 1000 then raise exception 'Observação muito longa'; end if;
        select etapa into v_etapa from public.novos_entregadores where id = p_id for update;
        if not found then raise exception 'Entregador não encontrado'; end if;
        update public.novos_entregadores set
          ultimo_atendente_id = auth.uid(), ultimo_atendente_nome = v_nome,
          ultimo_atendimento_em = now(), ultima_acao = 'Verificado', atualizado_em = now()
        where id = p_id;
        insert into public.novos_entregadores_historico (
          novo_entregador_id, autor_id, autor_nome, tipo, resultado, observacao, etapa_anterior, etapa_nova
        ) values (
          p_id, auth.uid(), v_nome, 'verificacao', 'Verificado', nullif(trim(coalesce(p_observacao, '')), ''), v_etapa, v_etapa
        );
      end $body$;

      create or replace function public.mover_novo_entregador(p_id text, p_etapa text)
      returns void language plpgsql security definer set search_path = '' as $body$
      declare v_nome text; v_etapa_anterior text; v_rotulo text;
      begin
        select nome into v_nome from public.colaboradores where id = auth.uid() and ativo;
        if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;
        if p_etapa is null or p_etapa not in ('novo','em_contato','aguardando') then
          raise exception 'Registre um atendimento para finalizar ou ativar o entregador';
        end if;
        select etapa into v_etapa_anterior from public.novos_entregadores where id = p_id for update;
        if not found then raise exception 'Entregador não encontrado'; end if;
        if v_etapa_anterior = p_etapa then return; end if;
        v_rotulo := case p_etapa when 'novo' then 'Novos cadastros' when 'em_contato' then 'Em contato' when 'aguardando' then 'Aguardando retorno' else p_etapa end;
        update public.novos_entregadores set
          etapa = p_etapa, aberto = true, ultimo_atendente_id = auth.uid(), ultimo_atendente_nome = v_nome,
          ultimo_atendimento_em = now(), ultima_acao = 'Movido para ' || v_rotulo, atualizado_em = now()
        where id = p_id;
        insert into public.novos_entregadores_historico (
          novo_entregador_id, autor_id, autor_nome, tipo, resultado, etapa_anterior, etapa_nova
        ) values (p_id, auth.uid(), v_nome, 'etapa', 'Movido para ' || v_rotulo, v_etapa_anterior, p_etapa);
      end $body$;

      create or replace function public.registrar_contato_novo_entregador(
        p_id text, p_canal text, p_resultado text, p_observacao text,
        p_acao text, p_data date, p_etapa text, p_topico text default null
      )
      returns void language plpgsql security definer set search_path = '' as $body$
      declare v_nome text; v_etapa_anterior text; v_aberto boolean; v_novo_retorno date;
      begin
        select nome into v_nome from public.colaboradores where id = auth.uid() and ativo;
        if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;
        if p_acao is null or p_acao not in ('manter','agendar','concluir')
          or p_etapa is null or p_etapa not in ('novo','em_contato','aguardando','ativado','encerrado')
          or p_canal is null or p_canal not in ('WhatsApp','Telegram','Ligação','Outro')
          or nullif(trim(p_resultado), '') is null or length(p_resultado) > 100
          or length(coalesce(p_observacao, '')) > 3000
          or length(coalesce(p_topico, '')) > 100
          or (p_acao = 'agendar' and (p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date))
        then raise exception 'Confira os dados do atendimento'; end if;
        select etapa into v_etapa_anterior from public.novos_entregadores where id = p_id for update;
        if not found then raise exception 'Entregador não encontrado'; end if;
        v_aberto := p_etapa in ('novo','em_contato','aguardando');
        update public.novos_entregadores set
          etapa = p_etapa, aberto = v_aberto,
          proximo_contato = case when not v_aberto or p_acao = 'concluir' then null when p_acao = 'agendar' then p_data else proximo_contato end,
          ultimo_atendente_id = auth.uid(), ultimo_atendente_nome = v_nome,
          ultimo_atendimento_em = now(), ultima_acao = trim(p_resultado), atualizado_em = now()
        where id = p_id returning proximo_contato into v_novo_retorno;
        insert into public.novos_entregadores_historico (
          novo_entregador_id, autor_id, autor_nome, tipo, canal, resultado, observacao,
          etapa_anterior, etapa_nova, retorno, topico
        ) values (
          p_id, auth.uid(), v_nome, 'contato', p_canal, trim(p_resultado),
          nullif(trim(coalesce(p_observacao, '')), ''), v_etapa_anterior, p_etapa, v_novo_retorno,
          nullif(trim(coalesce(p_topico, '')), '')
        );
      end $body$;

      create or replace function public.alternar_destaque_novo_entregador(p_id text, p_destaque boolean)
      returns void language plpgsql security definer set search_path = '' as $body$
      begin
        if not public.e_colaborador_ativo() then
          raise exception 'Acesso restrito a colaboradores aprovados';
        end if;
        update public.novos_entregadores
        set dados_origem = coalesce(dados_origem, '{}'::jsonb) || jsonb_build_object('Destaque', coalesce(p_destaque, false)),
            atualizado_em = now()
        where id = p_id;
        if not found then raise exception 'Entregador não encontrado'; end if;
      end $body$;

      create or replace function public.evolucao_novo_entregador(p_entregador_id text)
      returns table (semana text, prioridade text, motivo text, horas_online text, pedidos text, ofertas text, rejeicao_pct text, semanas_inativo text)
      language plpgsql stable security definer set search_path = '' as $body$
      begin
        if not public.e_colaborador_ativo() then
          raise exception 'Acesso restrito a colaboradores aprovados';
        end if;
        return query
        select i.semana, i.dados->'colunas'->>5, i.dados->'colunas'->>4, i.dados->'colunas'->>6,
          i.dados->'colunas'->>10, i.dados->'colunas'->>11, i.dados->'colunas'->>16, i.dados->'colunas'->>8
        from public.importacoes_semanais i
        where i.entregador_id = lower(trim(coalesce(p_entregador_id, '')))
        order by i.semana desc;
      end $body$;

      create or replace function public.status_producao_novos_entregadores(p_entregador_ids text[])
      returns table (entregador_id text, ultima_semana text, prioridade text, horas_online text, pedidos text, ja_rodou boolean, ultima_producao text)
      language plpgsql stable security definer set search_path = '' as $body$
      begin
        if not public.e_colaborador_ativo() then
          raise exception 'Acesso restrito a colaboradores aprovados';
        end if;
        if p_entregador_ids is null or cardinality(p_entregador_ids) = 0 then return; end if;
        return query
        with alvo as (select distinct lower(trim(x)) as eid from unnest(p_entregador_ids) as x where nullif(trim(x), '') is not null),
        ultima as (
          select distinct on (i.entregador_id) i.entregador_id, i.semana as ultima_semana,
            i.dados->'colunas'->>5 as prioridade, i.dados->'colunas'->>6 as horas_online,
            i.dados->'colunas'->>10 as pedidos, nullif(trim(coalesce(i.dados->'colunas'->>23, '')), '') as ultima_prod_col
          from public.importacoes_semanais i join alvo a on a.eid = i.entregador_id
          order by i.entregador_id, i.semana desc
        ),
        ultima_com_prod as (
          select distinct on (i.entregador_id) i.entregador_id,
            coalesce(nullif(trim(coalesce(i.dados->'colunas'->>23, '')), ''), i.semana) as ultima_producao
          from public.importacoes_semanais i join alvo a on a.eid = i.entregador_id
          where (case when replace(coalesce(i.dados->'colunas'->>6, ''), ',', '.') ~ '^[0-9]+(\.[0-9]+)?$' then replace(i.dados->'colunas'->>6, ',', '.')::numeric > 0 else false end)
             or (case when replace(coalesce(i.dados->'colunas'->>10, ''), ',', '.') ~ '^[0-9]+(\.[0-9]+)?$' then replace(i.dados->'colunas'->>10, ',', '.')::numeric > 0 else false end)
          order by i.entregador_id, i.semana desc
        )
        select u.entregador_id, u.ultima_semana, u.prioridade, u.horas_online, u.pedidos,
          (p.entregador_id is not null), coalesce(p.ultima_producao, u.ultima_prod_col, u.ultima_semana)
        from ultima u left join ultima_com_prod p on p.entregador_id = u.entregador_id;
      end $body$;
    $fn$;
  end if;
end
$$;

-- ============================================================================
-- 9. Filtra lider ativo em dados_minha_equipe, admin_listar_rbac e listar_equipes_gestao
-- ============================================================================
create or replace function public.dados_minha_equipe()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_equipe_id uuid;
  v_eq record;
begin
  if not public.tem_permissao('equipe.ver') then
    raise exception 'Seu cargo não possui acesso à aba Minha equipe';
  end if;
  v_equipe_id := public.minha_equipe_id();
  if v_equipe_id is null then
    return jsonb_build_object('equipe', null, 'membros', '[]'::jsonb);
  end if;
  select e.id, e.nome, e.descricao, l.id as lider_id, l.nome as lider_nome
  into v_eq
  from public.equipes e
  left join public.colaboradores l on l.id = e.lider_id and l.ativo
  where e.id = v_equipe_id;
  return jsonb_build_object(
    'equipe', jsonb_build_object('id', v_eq.id, 'nome', v_eq.nome, 'descricao', v_eq.descricao, 'lider_id', v_eq.lider_id, 'lider_nome', v_eq.lider_nome),
    'membros', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'nome', c.nome, 'papel', c.papel, 'cargo_nome', g.nome,
        'e_lider', (v_eq.lider_id = c.id),
        'ativos_total', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id),
        'retornos_pendentes', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id and k.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date),
        'novos_nao_vistos', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id and k.atribuido_em is not null and k.visto_em is null)
      ) order by (v_eq.lider_id = c.id) desc, c.nome, c.id)
      from public.equipe_membros em
      join public.colaboradores c on c.id = em.colaborador_id and c.ativo
      join public.cargos g on g.codigo = c.papel
      where em.equipe_id = v_equipe_id
    ), '[]'::jsonb)
  );
end
$$;

create or replace function public.listar_equipes_gestao()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.tem_permissao('equipes.gerir') then
    raise exception 'Acesso reservado a quem pode gerenciar equipes';
  end if;
  return jsonb_build_object(
    'equipes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', e.id, 'nome', e.nome, 'descricao', e.descricao,
        'lider_id', l.id, 'lider_nome', l.nome,
        'membros', coalesce((
          select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'papel', c.papel, 'cargo_nome', g.nome, 'e_lider', (l.id = c.id)) order by (l.id = c.id) desc, c.nome)
          from public.equipe_membros em
          join public.colaboradores c on c.id = em.colaborador_id and c.ativo
          join public.cargos g on g.codigo = c.papel
          where em.equipe_id = e.id
        ), '[]'::jsonb),
        'total_membros', (select count(*)::int from public.equipe_membros em join public.colaboradores c on c.id = em.colaborador_id and c.ativo where em.equipe_id = e.id),
        'casos_abertos', (select count(*)::int from public.casos k join public.equipe_membros em on em.colaborador_id = k.responsavel_id where k.aberto and em.equipe_id = e.id)
      ) order by e.nome)
      from public.equipes e left join public.colaboradores l on l.id = e.lider_id and l.ativo
    ), '[]'::jsonb),
    'colaboradores', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'nome', c.nome, 'papel', c.papel, 'cargo_nome', g.nome,
        'ativo', c.ativo, 'equipe_id', em.equipe_id, 'equipe_nome', e.nome,
        'e_lider', (e.lider_id = c.id),
        'ativos_total', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id)
      ) order by c.ativo desc, c.nome, c.id)
      from public.colaboradores c
      join public.cargos g on g.codigo = c.papel
      left join public.equipe_membros em on em.colaborador_id = c.id
      left join public.equipes e on e.id = em.equipe_id
      where c.ativo
    ), '[]'::jsonb)
  );
end
$$;

create or replace function public.admin_listar_rbac()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
  end if;
  return jsonb_build_object(
    'permissoes', coalesce((
      select jsonb_agg(jsonb_build_object('chave', p.chave, 'grupo', p.grupo, 'nome', p.nome, 'descricao', p.descricao, 'ordem', p.ordem, 'somente_admin', p.somente_admin) order by p.ordem, p.chave)
      from public.permissoes p
    ), '[]'::jsonb),
    'cargos', coalesce((
      select jsonb_agg(jsonb_build_object(
        'codigo', g.codigo, 'nome', g.nome, 'descricao', g.descricao, 'escopo', g.escopo, 'sistema', g.sistema,
        'permissoes', coalesce((select jsonb_agg(cp.permissao_chave order by cp.permissao_chave) from public.cargo_permissoes cp where cp.cargo_codigo = g.codigo), '[]'::jsonb),
        'total_usuarios', (select count(*)::int from public.colaboradores c where c.papel = g.codigo and c.ativo),
        'total_usuarios_inativos', (select count(*)::int from public.colaboradores c where c.papel = g.codigo and not c.ativo)
      ) order by (g.codigo = 'admin_geral') desc, g.sistema desc, g.nome)
      from public.cargos g
    ), '[]'::jsonb),
    'equipes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', e.id, 'nome', e.nome, 'descricao', e.descricao,
        'lider_id', l.id, 'lider_nome', l.nome,
        'membros', coalesce((
          select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'papel', c.papel, 'cargo_nome', g.nome, 'e_lider', (l.id = c.id)) order by (l.id = c.id) desc, c.nome)
          from public.equipe_membros em join public.colaboradores c on c.id = em.colaborador_id and c.ativo join public.cargos g on g.codigo = c.papel where em.equipe_id = e.id
        ), '[]'::jsonb),
        'total_membros', (select count(*)::int from public.equipe_membros em join public.colaboradores c on c.id = em.colaborador_id and c.ativo where em.equipe_id = e.id),
        'casos_abertos', (select count(*)::int from public.casos k join public.equipe_membros em on em.colaborador_id = k.responsavel_id where k.aberto and em.equipe_id = e.id)
      ) order by e.nome)
      from public.equipes e left join public.colaboradores l on l.id = e.lider_id and l.ativo
    ), '[]'::jsonb),
    'colaboradores', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'nome', c.nome, 'papel', c.papel, 'cargo_nome', g.nome,
        'ativo', c.ativo, 'equipe_id', em.equipe_id, 'equipe_nome', e.nome,
        'e_lider', (e.lider_id = c.id),
        'ativos_total', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id)
      ) order by c.ativo desc, c.nome, c.id)
      from public.colaboradores c join public.cargos g on g.codigo = c.papel
      left join public.equipe_membros em on em.colaborador_id = c.id left join public.equipes e on e.id = em.equipe_id
    ), '[]'::jsonb)
  );
end
$$;

-- Reaplica revoke/grant nas funções recriadas
revoke all on function
  public.desativar_colaborador(uuid, boolean),
  public.reativar_colaborador(uuid),
  public.remover_lote_do_historico(uuid),
  public.salvar_equipe(uuid, text, text, uuid, uuid[]),
  public.excluir_equipe(uuid),
  public.definir_equipe_colaborador(uuid, uuid),
  public.meu_dia(integer),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid),
  public.dados_minha_equipe(),
  public.listar_equipes_gestao(),
  public.admin_listar_rbac()
from public, anon;

grant execute on function
  public.desativar_colaborador(uuid, boolean),
  public.reativar_colaborador(uuid),
  public.remover_lote_do_historico(uuid),
  public.salvar_equipe(uuid, text, text, uuid, uuid[]),
  public.excluir_equipe(uuid),
  public.definir_equipe_colaborador(uuid, uuid),
  public.meu_dia(integer),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid),
  public.dados_minha_equipe(),
  public.listar_equipes_gestao(),
  public.admin_listar_rbac()
to authenticated;

notify pgrst, 'reload schema';
commit;
