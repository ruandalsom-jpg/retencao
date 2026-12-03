-- Permite que o colaborador assuma ("Pegar caso") um caso aberto sem responsável
-- de um entregador que já esteve em sua carteira em ciclo anterior.
begin;

create or replace function public.pegar_caso_aberto(p_caso_ativo_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_responsavel uuid;
begin
  if not exists (select 1 from public.colaboradores where id = auth.uid()) then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;

  select entregador_id, aberto, responsavel_id
  into v_entregador_id, v_aberto, v_responsavel
  from public.casos
  where id = p_caso_ativo_id
  for update;

  if not found or not v_aberto then
    raise exception 'Este caso não está mais aberto.';
  end if;

  if v_responsavel is not null then
    if v_responsavel = auth.uid() then
      return;
    end if;
    raise exception 'Este caso já foi atribuído a outro colaborador.';
  end if;

  if not public.e_supervisor() and not exists (
    select 1 from public.casos
    where entregador_id = v_entregador_id and responsavel_id = auth.uid()
  ) then
    raise exception 'Você só pode pegar casos sem responsável de entregadores que já passaram pela sua carteira.';
  end if;

  update public.casos
  set responsavel_id = auth.uid(),
      atribuido_em = now(),
      visto_em = now()
  where id = p_caso_ativo_id;
end
$$;

revoke all on function public.pegar_caso_aberto(text) from public, anon;
grant execute on function public.pegar_caso_aberto(text) to authenticated;

notify pgrst, 'reload schema';
commit;
