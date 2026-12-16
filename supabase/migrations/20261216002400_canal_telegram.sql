-- Libera 'Telegram' como opção válida de canal em registrar_contato e registrar_contato_novo_entregador.
begin;

create or replace function public.registrar_contato(
  p_id text,
  p_canal text,
  p_resultado text,
  p_observacao text,
  p_acao text,
  p_data date,
  p_etapa text,
  p_topico text default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_reabrir boolean;
  v_ativo record;
  v_etapa_nome text;
  novo_retorno date;
begin
  if p_acao is null or p_acao not in ('manter','agendar','concluir')
    or p_etapa is null or p_etapa not in ('novo','em_contato','aguardando','recuperado','encerrado')
    or p_canal is null or p_canal not in ('WhatsApp','Telegram','Ligação','Outro')
    or nullif(trim(p_resultado),'') is null or length(p_resultado)>100
    or length(coalesce(p_observacao,''))>3000
    or length(coalesce(p_topico,''))>100
    or (p_acao='agendar' and (p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date))
  then raise exception 'Confira os dados do atendimento'; end if;

  select entregador_id, aberto into v_entregador_id, v_aberto
  from public.casos
  where id = p_id and (responsavel_id = auth.uid() or public.e_supervisor())
  for update;

  if not found then raise exception 'Caso indisponível'; end if;

  v_reabrir := p_etapa in ('novo','em_contato','aguardando');

  if not v_aberto and v_reabrir then
    select c.id, c.etapa, coalesce(col.nome, 'Sem responsável') as responsavel_nome
    into v_ativo
    from public.casos c
    left join public.colaboradores col on col.id = c.responsavel_id
    where c.entregador_id = v_entregador_id and c.aberto and c.id <> p_id
    limit 1;

    if found then
      v_etapa_nome := case v_ativo.etapa
        when 'novo' then 'Novos casos'
        when 'em_contato' then 'Em contato'
        when 'aguardando' then 'Aguardando retorno'
        else v_ativo.etapa
      end;
      raise exception 'Este entregador já possui outro caso aberto: % (etapa: % · responsável: %).',
        v_ativo.id, v_etapa_nome, v_ativo.responsavel_nome;
    end if;
  end if;

  update public.casos set
    etapa = p_etapa,
    aberto = v_reabrir,
    proximo_contato = case when not v_reabrir or p_acao = 'concluir' then null
      when p_acao = 'agendar' then p_data else proximo_contato end
  where id = p_id
  returning proximo_contato into novo_retorno;

  insert into public.contatos(caso_id, autor_id, resultado, observacao, canal, retorno, topico)
  values (p_id, auth.uid(), p_resultado, p_observacao, p_canal, novo_retorno, nullif(trim(coalesce(p_topico, '')), ''));
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

create or replace function public.registrar_contato_novo_entregador(
  p_id text,
  p_canal text,
  p_resultado text,
  p_observacao text,
  p_acao text,
  p_data date,
  p_etapa text,
  p_topico text default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_nome text;
  v_etapa_anterior text;
  v_aberto boolean;
  v_novo_retorno date;
begin
  select nome into v_nome from public.colaboradores where id = auth.uid();
  if v_nome is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  if p_acao is null or p_acao not in ('manter','agendar','concluir')
    or p_etapa is null or p_etapa not in ('novo','em_contato','aguardando','ativado','encerrado')
    or p_canal is null or p_canal not in ('WhatsApp','Telegram','Ligação','Outro')
    or nullif(trim(p_resultado), '') is null or length(p_resultado) > 100
    or length(coalesce(p_observacao, '')) > 3000
    or length(coalesce(p_topico, '')) > 100
    or (p_acao = 'agendar' and (p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date))
  then
    raise exception 'Confira os dados do atendimento';
  end if;

  select etapa into v_etapa_anterior from public.novos_entregadores where id = p_id for update;
  if not found then raise exception 'Entregador não encontrado'; end if;

  v_aberto := p_etapa in ('novo','em_contato','aguardando');

  update public.novos_entregadores set
    etapa = p_etapa,
    aberto = v_aberto,
    proximo_contato = case
      when not v_aberto or p_acao = 'concluir' then null
      when p_acao = 'agendar' then p_data
      else proximo_contato
    end,
    ultimo_atendente_id = auth.uid(),
    ultimo_atendente_nome = v_nome,
    ultimo_atendimento_em = now(),
    ultima_acao = trim(p_resultado),
    atualizado_em = now()
  where id = p_id
  returning proximo_contato into v_novo_retorno;

  insert into public.novos_entregadores_historico (
    novo_entregador_id, autor_id, autor_nome, tipo, canal, resultado, observacao,
    etapa_anterior, etapa_nova, retorno, topico
  ) values (
    p_id, auth.uid(), v_nome, 'contato', p_canal, trim(p_resultado),
    nullif(trim(coalesce(p_observacao, '')), ''), v_etapa_anterior, p_etapa, v_novo_retorno,
    nullif(trim(coalesce(p_topico, '')), '')
  );
end
$$;

revoke all on function
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.registrar_contato_novo_entregador(text, text, text, text, text, date, text, text)
from public, anon;

grant execute on function
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.registrar_contato_novo_entregador(text, text, text, text, text, date, text, text)
to authenticated;

notify pgrst, 'reload schema';
commit;
