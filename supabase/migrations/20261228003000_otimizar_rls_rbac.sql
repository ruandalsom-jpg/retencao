-- Hotfix de performance (elimina statement timeout ao carregar a Carteira geral / Semanas):
-- Substitui chamadas por linha (pode_ver_caso(responsavel_id) / mesma_equipe(id)) nas policies RLS
-- por expressões InitPlan (0 argumentos, avaliadas 1 única vez por consulta) + array colega_equipe_ids().
begin;

-- 1. Helpers 0-arg (InitPlan-friendly: PostgreSQL avalia 1x por query em vez de 1x por linha)
create or replace function public.e_colaborador_ativo()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.colaboradores
    where id = auth.uid() and ativo
  )
$$;

create or replace function public.e_supervisor()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.colaboradores c
    join public.cargos g on g.codigo = c.papel
    where c.id = auth.uid()
      and c.ativo
      and (
        g.escopo = 'todos'
        or exists (
          select 1 from public.cargo_permissoes cp
          where cp.cargo_codigo = c.papel and cp.permissao_chave = 'rbac.admin'
        )
      )
  )
$$;

create or replace function public.pode_ver_minha_equipe()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.colaboradores c
    join public.cargos g on g.codigo = c.papel
    where c.id = auth.uid()
      and c.ativo
      and (
        g.escopo = 'equipe'
        or exists (
          select 1 from public.cargo_permissoes cp
          where cp.cargo_codigo = c.papel and cp.permissao_chave = 'equipe.ver'
        )
      )
  )
$$;

create or replace function public.colegas_equipe_ids()
returns uuid[] language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(outro.colaborador_id), array[]::uuid[])
  from public.equipe_membros eu
  join public.equipe_membros outro on outro.equipe_id = eu.equipe_id
  join public.colaboradores c on c.id = eu.colaborador_id
  where eu.colaborador_id = auth.uid()
    and c.ativo
$$;

revoke all on function
  public.e_colaborador_ativo(),
  public.e_supervisor(),
  public.pode_ver_minha_equipe(),
  public.colegas_equipe_ids()
from public, anon;

grant execute on function
  public.e_colaborador_ativo(),
  public.e_supervisor(),
  public.pode_ver_minha_equipe(),
  public.colegas_equipe_ids()
to authenticated;

-- 2. Policies RLS sem chamadas correlacionadas por linha
drop policy if exists acesso_carteira on public.casos;
create policy acesso_carteira on public.casos
  for select to authenticated using (
    (select public.e_supervisor())
    or (
      (select public.e_colaborador_ativo())
      and (
        responsavel_id = (select auth.uid())
        or (
          responsavel_id is null
          and (select public.tem_permissao('carteira.ver_sem_responsavel'))
        )
        or (
          (select public.pode_ver_minha_equipe())
          and responsavel_id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
        )
      )
    )
  );

drop policy if exists supervisor_le_equipe on public.colaboradores;
create policy supervisor_le_equipe on public.colaboradores
  for select to authenticated using (
    (select public.e_supervisor())
    or (select public.tem_permissao('acessos.aprovar'))
    or (select public.tem_permissao('acessos.gerir_papeis'))
    or (select public.tem_permissao('acessos.desativar_reativar'))
    or (select public.tem_permissao('distribuicao.ver'))
    or (select public.tem_permissao('dashboard.equipe'))
    or (select public.tem_permissao('lotes.ver'))
    or (
      (select public.pode_ver_minha_equipe())
      and id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
    )
  );

drop policy if exists acesso_atribuicoes on public.atribuicoes;
create policy acesso_atribuicoes on public.atribuicoes
  for select to authenticated using (
    (select public.e_supervisor())
    or (
      (select public.escopo_usuario()) = 'equipe'
      and responsavel_id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
    )
  );

drop policy if exists ler_lotes on public.lotes_distribuicao;
create policy ler_lotes on public.lotes_distribuicao
  for select to authenticated using (
    responsavel_id = (select auth.uid())
    or (select public.e_supervisor())
    or (
      (select public.tem_permissao('lotes.ver'))
      and (
        supervisor_id = (select auth.uid())
        or responsavel_id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
      )
    )
  );

drop policy if exists supervisor_le_remocoes on public.remocoes_atribuicao;
create policy supervisor_le_remocoes on public.remocoes_atribuicao
  for select to authenticated using (
    (select public.e_supervisor())
    or (
      (select public.escopo_usuario()) = 'equipe'
      and responsavel_anterior_id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
    )
  );

-- 3. resumo_operacao() também sem chamadas por linha
do $$
declare
  v_tem_removida boolean;
begin
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'novidades' and column_name = 'removida_em'
  ) into v_tem_removida;

  if v_tem_removida then
    execute $fn$
      create or replace function public.resumo_operacao()
      returns jsonb language sql stable security invoker set search_path = '' as $body$
        select jsonb_build_object('versao', 9,
          'novidades', (select count(*) from public.novidades where lida_em is null and removida_em is null),
          'novos', (select count(*) from public.casos where aberto and responsavel_id = auth.uid() and atribuido_em is not null and visto_em is null),
          'retornos', (select count(*) from public.casos where aberto
            and proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date
            and (
              (select public.e_supervisor())
              or responsavel_id = (select auth.uid())
              or (
                (select public.escopo_usuario()) = 'equipe'
                and responsavel_id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
              )
            )),
          'semana', (select max(ultima_semana) from public.casos));
      $body$;
    $fn$;
  else
    execute $fn$
      create or replace function public.resumo_operacao()
      returns jsonb language sql stable security invoker set search_path = '' as $body$
        select jsonb_build_object('versao', 8,
          'novidades', (select count(*) from public.novidades where lida_em is null),
          'novos', (select count(*) from public.casos where aberto and responsavel_id = auth.uid() and atribuido_em is not null and visto_em is null),
          'retornos', (select count(*) from public.casos where aberto
            and proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date
            and (
              (select public.e_supervisor())
              or responsavel_id = (select auth.uid())
              or (
                (select public.escopo_usuario()) = 'equipe'
                and responsavel_id = any(coalesce((select public.colegas_equipe_ids()), array[]::uuid[]))
              )
            )),
          'semana', (select max(ultima_semana) from public.casos));
      $body$;
    $fn$;
  end if;
end
$$;

-- 4. Índices para acelerar filtros de semana e ordenação padrão da Carteira
create index if not exists casos_semana_entrada_idx on public.casos (semana_entrada desc);
create index if not exists casos_ordenacao_carteira_idx on public.casos (visto_em asc nulls first, atribuido_em desc nulls last, semana_entrada desc, id);

notify pgrst, 'reload schema';
commit;
