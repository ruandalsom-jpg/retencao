create or replace function public.mover_caso(p_id text, p_etapa text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
begin
  if p_etapa is null or p_etapa not in ('novo','em_contato','aguardando') then
    raise exception 'Registre um contato para encerrar o caso';
  end if;

  select entregador_id, aberto into v_entregador_id, v_aberto
  from public.casos
  where id = p_id and (responsavel_id = auth.uid() or public.e_supervisor())
  for update;

  if not found then raise exception 'Caso indisponível'; end if;

  if not v_aberto and exists (
    select 1 from public.casos
    where entregador_id = v_entregador_id and aberto and id <> p_id
  ) then
    raise exception 'Este entregador já possui outro caso aberto na carteira.';
  end if;

  update public.casos set etapa = p_etapa, aberto = true
  where id = p_id;
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

create or replace function public.registrar_contato(p_id text, p_canal text, p_resultado text,
    p_observacao text, p_acao text, p_data date, p_etapa text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_reabrir boolean;
  novo_retorno date;
begin
  if p_acao is null or p_acao not in ('manter','agendar','concluir')
    or p_etapa is null or p_etapa not in ('novo','em_contato','aguardando','recuperado','encerrado')
    or p_canal is null or p_canal not in ('WhatsApp','Ligação','Outro')
    or nullif(trim(p_resultado),'') is null or length(p_resultado)>100
    or length(coalesce(p_observacao,''))>3000
    or (p_acao='agendar' and (p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date))
  then raise exception 'Confira os dados do atendimento'; end if;

  select entregador_id, aberto into v_entregador_id, v_aberto
  from public.casos
  where id = p_id and (responsavel_id = auth.uid() or public.e_supervisor())
  for update;

  if not found then raise exception 'Caso indisponível'; end if;

  v_reabrir := p_etapa in ('novo','em_contato','aguardando');

  if not v_aberto and v_reabrir and exists (
    select 1 from public.casos
    where entregador_id = v_entregador_id and aberto and id <> p_id
  ) then
    raise exception 'Este entregador já possui outro caso aberto na carteira.';
  end if;

  update public.casos set
    etapa = p_etapa,
    aberto = v_reabrir,
    proximo_contato = case when not v_reabrir or p_acao = 'concluir' then null
      when p_acao = 'agendar' then p_data else proximo_contato end
  where id = p_id
  returning proximo_contato into novo_retorno;

  insert into public.contatos(caso_id, autor_id, resultado, observacao, canal, retorno)
  values (p_id, auth.uid(), p_resultado, p_observacao, p_canal, novo_retorno);
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

revoke all on function public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text) from public, anon;
grant execute on function public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text) to authenticated;
