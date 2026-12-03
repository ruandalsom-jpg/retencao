-- Mensagem detalhada ao tentar reabrir um caso quando já existe outro aberto
-- e consulta do caso ativo do entregador para ação rápida na gaveta.
begin;

create or replace function public.mover_caso(p_id text, p_etapa text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_ativo record;
  v_etapa_nome text;
begin
  if p_etapa is null or p_etapa not in ('novo','em_contato','aguardando') then
    raise exception 'Registre um contato para encerrar o caso';
  end if;

  select entregador_id, aberto into v_entregador_id, v_aberto
  from public.casos
  where id = p_id and (responsavel_id = auth.uid() or public.e_supervisor())
  for update;

  if not found then raise exception 'Caso indisponível'; end if;

  if not v_aberto then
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
  v_ativo record;
  v_etapa_nome text;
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

  insert into public.contatos(caso_id, autor_id, resultado, observacao, canal, retorno)
  values (p_id, auth.uid(), p_resultado, p_observacao, p_canal, novo_retorno);
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

create or replace function public.caso_aberto_do_entregador(p_caso_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_ativo record;
begin
  select entregador_id, aberto into v_entregador_id, v_aberto
  from public.casos
  where id = p_caso_id and (responsavel_id = auth.uid() or public.e_supervisor());

  if not found or v_aberto then
    return null;
  end if;

  select
    c.id,
    c.entregador_id,
    c.praca,
    c.semana_entrada,
    c.ultima_semana,
    c.motivo,
    c.prioridade,
    c.prioridade_atual,
    c.etapa,
    c.aberto,
    c.proximo_contato,
    c.responsavel_id,
    coalesce(col.nome, 'Sem responsável') as responsavel_nome,
    c.dados_origem->>'NomeDriver' as nome_entregador,
    c.dados_origem->>'Destaque' as destaque,
    (c.responsavel_id = auth.uid() or public.e_supervisor()) as pode_abrir
  into v_ativo
  from public.casos c
  left join public.colaboradores col on col.id = c.responsavel_id
  where c.entregador_id = v_entregador_id and c.aberto and c.id <> p_caso_id
  limit 1;

  if not found then
    return null;
  end if;

  return to_jsonb(v_ativo);
end
$$;

revoke all on function
  public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text),
  public.caso_aberto_do_entregador(text)
from public, anon;

grant execute on function
  public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text),
  public.caso_aberto_do_entregador(text)
to authenticated;

notify pgrst, 'reload schema';
commit;
