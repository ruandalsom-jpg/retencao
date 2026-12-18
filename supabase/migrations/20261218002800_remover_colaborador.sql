-- Fluxo seguro de remoção (desativação) e reativação de contas de colaboradores:
-- 1. Preserva 100% do histórico de contatos, lotes e auditoria (sem quebrar FKs).
-- 2. Bloqueia imediatamente o acesso via RLS e RPCs (ativo = false).
-- 3. Devolve automaticamente os casos abertos do colaborador para "Sem responsável" (com auditoria).
-- 4. Permite reativar a conta futuramente em Acessos.
begin;

alter table public.colaboradores add column if not exists ativo boolean not null default true;
alter table public.colaboradores add column if not exists desativado_em timestamptz;

create or replace function public.e_supervisor()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.colaboradores
    where id = auth.uid() and ativo and papel in ('supervisor', 'analista_dados')
  )
$$;
revoke all on function public.e_supervisor() from public, anon;
grant execute on function public.e_supervisor() to authenticated;

-- Atualiza RLS de casos para exigir colaborador ativo
drop policy if exists acesso_carteira on public.casos;
create policy acesso_carteira on public.casos
  for select to authenticated using (
    (responsavel_id = (select auth.uid()) and exists (
      select 1 from public.colaboradores where id = (select auth.uid()) and ativo
    ))
    or (select public.e_supervisor())
  );

-- Atualiza RLS de novos_entregadores para exigir colaborador ativo
do $$
begin
  if to_regclass('public.novos_entregadores') is not null then
    drop policy if exists acesso_novos_entregadores on public.novos_entregadores;
    create policy acesso_novos_entregadores on public.novos_entregadores
      for select to authenticated using (
        exists (select 1 from public.colaboradores where id = (select auth.uid()) and ativo)
      );
  end if;
  if to_regclass('public.novos_entregadores_historico') is not null then
    drop policy if exists acesso_novos_entregadores_historico on public.novos_entregadores_historico;
    create policy acesso_novos_entregadores_historico on public.novos_entregadores_historico
      for select to authenticated using (
        exists (select 1 from public.colaboradores where id = (select auth.uid()) and ativo)
      );
  end if;
end
$$;

-- Exclui contas desativadas da carga_colaboradores (distribuição / movimentação)
create or replace function public.carga_colaboradores()
returns table(id uuid, nome text, ativos bigint, retornos bigint, novos bigint)
language sql stable security definer set search_path = '' as $$
  select c.id, c.nome,
    count(k.id) filter (where k.aberto) as ativos,
    count(k.id) filter (where k.aberto and k.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date) as retornos,
    count(k.id) filter (where k.aberto and k.atribuido_em is not null and k.visto_em is null) as novos
  from public.colaboradores c
  left join public.casos k on k.responsavel_id = c.id
  where public.e_supervisor() and c.papel = 'colaborador' and c.ativo
  group by c.id, c.nome
  order by c.nome, c.id
$$;

-- Desativa colaborador e opcionalmente devolve casos abertos para Sem responsável
create or replace function public.desativar_colaborador(
  p_id uuid,
  p_liberar_casos boolean default true
)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_liberados integer := 0;
begin
  if not public.e_supervisor() then
    raise exception 'Remoção reservada a supervisores';
  end if;
  if p_id is null or p_id = auth.uid() then
    raise exception 'Você não pode remover sua própria conta';
  end if;

  perform pg_advisory_xact_lock(421704);
  if not public.e_supervisor() then
    raise exception 'Sua permissão de supervisão foi alterada';
  end if;

  update public.colaboradores
  set ativo = false, desativado_em = now()
  where id = p_id and ativo;

  if not found then
    raise exception 'Colaborador não encontrado ou já removido';
  end if;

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

-- Reativa uma conta previamente removida
create or replace function public.reativar_colaborador(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.e_supervisor() then
    raise exception 'Reativação reservada a supervisores';
  end if;

  update public.colaboradores
  set ativo = true, desativado_em = null
  where id = p_id and not ativo;

  if not found then
    raise exception 'Conta não encontrada ou já está ativa';
  end if;
end
$$;

revoke all on function
  public.carga_colaboradores(),
  public.desativar_colaborador(uuid, boolean),
  public.reativar_colaborador(uuid)
from public, anon;

grant execute on function
  public.carga_colaboradores(),
  public.desativar_colaborador(uuid, boolean),
  public.reativar_colaborador(uuid)
to authenticated;

notify pgrst, 'reload schema';
commit;
