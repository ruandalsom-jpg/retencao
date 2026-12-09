-- Quadro de demandas administrativas exclusivo para supervisores
-- (A fazer, Em andamento, Concluído) com prioridade, prazo, colaborador vinculado e auditoria.
begin;

create table if not exists public.demandas_admin (
  id uuid primary key default gen_random_uuid(),
  titulo text not null check (length(trim(titulo)) between 1 and 180),
  descricao text,
  status text not null default 'a_fazer'
    check (status in ('a_fazer', 'em_andamento', 'concluido')),
  prioridade text not null default 'media'
    check (prioridade in ('alta', 'media', 'baixa')),
  prazo date,
  colaborador_id uuid references public.colaboradores(id) on delete set null,
  praca text,
  criado_por uuid not null references public.colaboradores(id),
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  concluido_em timestamptz
);

create index if not exists demandas_admin_status_idx
  on public.demandas_admin (status, prioridade, prazo nulls last, criado_em desc);

alter table public.demandas_admin enable row level security;

drop policy if exists supervisor_le_demandas on public.demandas_admin;
create policy supervisor_le_demandas on public.demandas_admin
  for select to authenticated using ((select public.e_supervisor()));

revoke all on public.demandas_admin from anon, authenticated;
grant select on public.demandas_admin to authenticated;

create or replace function public.criar_demanda_admin(
  p_titulo text,
  p_descricao text default null,
  p_prioridade text default 'media',
  p_prazo date default null,
  p_colaborador_id uuid default null,
  p_praca text default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  if not public.e_supervisor() then
    raise exception 'Espaço de demandas reservado a supervisores';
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

  insert into public.demandas_admin (
    titulo, descricao, prioridade, prazo, colaborador_id, praca, criado_por
  ) values (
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
end
$$;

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
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.e_supervisor() then
    raise exception 'Espaço de demandas reservado a supervisores';
  end if;
  if p_status is not null and p_status not in ('a_fazer', 'em_andamento', 'concluido') then
    raise exception 'Status inválido';
  end if;
  if p_prioridade is not null and p_prioridade not in ('alta', 'media', 'baixa') then
    raise exception 'Prioridade inválida';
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
end
$$;

create or replace function public.excluir_demanda_admin(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.e_supervisor() then
    raise exception 'Espaço de demandas reservado a supervisores';
  end if;
  delete from public.demandas_admin where id = p_id;
  if not found then
    raise exception 'Demanda não encontrada';
  end if;
end
$$;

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

notify pgrst, 'reload schema';
commit;
