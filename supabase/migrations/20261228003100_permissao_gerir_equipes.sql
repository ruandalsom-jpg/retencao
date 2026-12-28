-- Separa a permissão de gerenciar Equipes (equipes.gerir) da administração completa de RBAC (rbac.admin).
-- Marcada por padrão em 'admin_geral' e 'supervisor'.
-- Cargos e permissões (admin_listar_rbac, salvar_cargo, excluir_cargo) continuam exclusivos do Administrador Geral.
begin;

-- 1. Nova permissão no catálogo (editável no checklist de RBAC)
insert into public.permissoes (chave, grupo, nome, descricao, ordem, somente_admin) values
  (
    'equipes.gerir',
    'Equipe',
    'Criar e gerenciar equipes',
    'Cria, edita e exclui equipes, define líder e vincula colaboradores (sem alterar cargos ou permissões).',
    85,
    false
  )
on conflict (chave) do update set
  grupo = excluded.grupo,
  nome = excluded.nome,
  descricao = excluded.descricao,
  ordem = excluded.ordem,
  somente_admin = excluded.somente_admin;

-- Marcada por padrão em admin_geral e supervisor
insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
select g.codigo, 'equipes.gerir'
from public.cargos g
where g.codigo in ('admin_geral', 'supervisor')
on conflict do nothing;

-- 2. RLS de equipes / equipe_membros permite leitura global para quem possui equipes.gerir
drop policy if exists ler_equipes on public.equipes;
create policy ler_equipes on public.equipes for select to authenticated
  using (
    (select public.e_supervisor())
    or (select public.tem_permissao('equipes.gerir'))
    or id = (select public.minha_equipe_id())
  );

drop policy if exists ler_equipe_membros on public.equipe_membros;
create policy ler_equipe_membros on public.equipe_membros for select to authenticated
  using (
    (select public.e_supervisor())
    or (select public.tem_permissao('equipes.gerir'))
    or equipe_id = (select public.minha_equipe_id())
  );

-- 3. RPC dedicada de leitura para a tela Equipes (não expõe edição de cargos nem permissões)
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
        'lider_id', e.lider_id, 'lider_nome', l.nome,
        'membros', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', c.id, 'nome', c.nome, 'papel', c.papel, 'cargo_nome', g.nome,
            'e_lider', (e.lider_id = c.id)
          ) order by (e.lider_id = c.id) desc, c.nome)
          from public.equipe_membros em
          join public.colaboradores c on c.id = em.colaborador_id and c.ativo
          join public.cargos g on g.codigo = c.papel
          where em.equipe_id = e.id
        ), '[]'::jsonb),
        'total_membros', (
          select count(*)::int from public.equipe_membros em
          join public.colaboradores c on c.id = em.colaborador_id and c.ativo
          where em.equipe_id = e.id
        ),
        'casos_abertos', (
          select count(*)::int from public.casos k
          join public.equipe_membros em on em.colaborador_id = k.responsavel_id
          where k.aberto and em.equipe_id = e.id
        )
      ) order by e.nome)
      from public.equipes e
      left join public.colaboradores l on l.id = e.lider_id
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

-- 4. Libera RPCs de gestão de equipes para quem possui equipes.gerir (além do admin_geral)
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
begin
  if not public.tem_permissao('equipes.gerir') then
    raise exception 'Acesso reservado a quem pode gerenciar equipes';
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
  delete from public.equipes where id = p_id;
  if not found then
    raise exception 'Equipe não encontrada.';
  end if;
end
$$;

create or replace function public.definir_equipe_colaborador(p_colaborador_id uuid, p_equipe_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.tem_permissao('equipes.gerir') then
    raise exception 'Acesso reservado a quem pode gerenciar equipes';
  end if;
  if not exists (select 1 from public.colaboradores where id = p_colaborador_id and ativo) then
    raise exception 'Colaborador ativo não encontrado.';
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

revoke all on function
  public.listar_equipes_gestao(),
  public.salvar_equipe(uuid, text, text, uuid, uuid[]),
  public.excluir_equipe(uuid),
  public.definir_equipe_colaborador(uuid, uuid)
from public, anon;

grant execute on function
  public.listar_equipes_gestao(),
  public.salvar_equipe(uuid, text, text, uuid, uuid[]),
  public.excluir_equipe(uuid),
  public.definir_equipe_colaborador(uuid, uuid)
to authenticated;

notify pgrst, 'reload schema';
commit;
