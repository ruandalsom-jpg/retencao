-- Vistoria completa de fluxos + Evolução Borboleta:
-- 1. registrar_contato():
--    - Usa CelularManual (quando existir) ao registrar celular_fechamento na quarentena 2A.
--    - Dá baixa automática em proximo_contato vencido/de hoje quando o colaborador atende o caso
--      com p_acao = 'manter' (preservando datas futuras > hoje), evitando que casos já trabalhados
--      hoje fiquem presos eternamente como "Vencido" em Meu dia e Retornos.
-- 2. meu_dia(p_pagina, p_filtro):
--    - Assinatura única retrocompatível (default null em p_filtro, zero PGRST203).
--    - Permite filtrar por 'vencidos', 'hoje' ou 'primeiros' ao clicar nos cards.
--    - Retorna atendidos_hoje (progresso real do turno), total_filtrado e campos ricos do card
--      (canal_preferido, ultima_semana, ultimo_contato_em, ultimo_contato_resultado, ultimo_acesso_em).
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
  v_etapa_ant text;
  v_responsavel_id uuid;
  v_celular text;
  v_reabrir boolean;
  v_ativo record;
  v_etapa_nome text;
  v_hoje date;
  v_res_norm text;
  v_bloqueio date;
  v_desfecho text;
  novo_retorno date;
begin
  v_hoje := (now() at time zone 'America/Sao_Paulo')::date;
  if p_acao is null or p_acao not in ('manter', 'agendar', 'concluir')
    or p_etapa is null or p_etapa not in ('novo', 'em_contato', 'aguardando', 'recuperado', 'encerrado')
    or p_canal is null or p_canal not in ('WhatsApp', 'Telegram', 'Ligação', 'Outro')
    or nullif(trim(p_resultado), '') is null or length(p_resultado) > 100
    or length(coalesce(p_observacao, '')) > 3000
    or length(coalesce(p_topico, '')) > 100
    or (p_acao = 'agendar' and (p_data is null or p_data < v_hoje))
  then
    raise exception 'Confira os dados do atendimento';
  end if;

  select
    entregador_id,
    aberto,
    etapa,
    responsavel_id,
    coalesce(nullif(dados_origem->>'CelularManual', ''), dados_origem->>'Celular', '')
  into v_entregador_id, v_aberto, v_etapa_ant, v_responsavel_id, v_celular
  from public.casos
  where id = p_id
  for update;

  if not found or not public.pode_editar_caso(v_responsavel_id) then
    raise exception 'Você não tem permissão para registrar atendimento neste caso';
  end if;

  v_reabrir := p_etapa in ('novo', 'em_contato', 'aguardando');
  v_res_norm := public.norm_texto(p_resultado);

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

  if not v_reabrir then
    v_desfecho := case when p_etapa = 'recuperado' then 'recuperado_humano' else 'encerrado_manual' end;
    v_bloqueio := case
      when p_etapa = 'encerrado' and v_res_norm = 'numero invalido' then v_hoje + 30
      when p_etapa = 'encerrado' and v_res_norm = 'recusou' then v_hoje + 60
      else null
    end;
  end if;

  insert into public.contatos(caso_id, autor_id, resultado, observacao, canal, retorno, topico)
  values (
    p_id, auth.uid(), trim(p_resultado), p_observacao, p_canal,
    case when not v_reabrir or p_acao = 'concluir' then null when p_acao = 'agendar' then p_data else null end,
    nullif(trim(coalesce(p_topico, '')), '')
  );

  update public.casos set
    etapa = p_etapa,
    aberto = v_reabrir,
    proximo_contato = case
      when not v_reabrir or p_acao = 'concluir' then null
      when p_acao = 'agendar' then p_data
      when proximo_contato <= v_hoje then null
      else proximo_contato
    end,
    responsavel_id = case when not v_reabrir then null else responsavel_id end,
    atribuido_em = case when not v_reabrir then null else atribuido_em end,
    visto_em = case when not v_reabrir then null else visto_em end,
    ultimo_desfecho = case when not v_reabrir then v_desfecho else null end,
    reabertura_bloqueada_ate = case when not v_reabrir then v_bloqueio else null end,
    fechado_em = case when not v_reabrir then now() else null end,
    fechado_por = case when not v_reabrir then auth.uid() else null end
  where id = p_id
  returning proximo_contato into novo_retorno;

  if v_reabrir and p_acao = 'manter' and novo_retorno is not null then
    update public.contatos
    set retorno = novo_retorno
    where id = (select max(id) from public.contatos where caso_id = p_id and autor_id = auth.uid());
  end if;

  if not v_reabrir then
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, motivo, detalhe
    ) values (
      p_id,
      case when p_etapa = 'recuperado' then 'recuperado_manual' else 'fechado_manual' end,
      v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(), trim(p_resultado),
      jsonb_strip_nulls(jsonb_build_object(
        'canal', p_canal,
        'reabertura_bloqueada_ate', v_bloqueio,
        'celular_fechamento', case when v_res_norm = 'numero invalido' then nullif(v_celular, '') else null end
      ))
    );
  elsif not v_aberto then
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, motivo, detalhe
    ) values (
      p_id, 'reaberto_manual', v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(),
      trim(p_resultado), jsonb_build_object('canal', p_canal)
    );
  elsif v_etapa_ant <> p_etapa then
    insert into public.eventos_caso(
      caso_id, tipo, etapa_anterior, etapa_nova, responsavel_anterior_id,
      autor_id, motivo
    ) values (
      p_id, 'movido_etapa', v_etapa_ant, p_etapa, v_responsavel_id, auth.uid(),
      trim(p_resultado)
    );
  end if;
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

drop function if exists public.meu_dia(integer);
drop function if exists public.meu_dia(integer, text);

create or replace function public.meu_dia(
  p_pagina integer default 0,
  p_filtro text default null
)
returns jsonb language sql stable security invoker set search_path = '' as $$
  with dia as (
    select
      (now() at time zone 'America/Sao_Paulo')::date as hoje,
      ((now() at time zone 'America/Sao_Paulo')::date::timestamp at time zone 'America/Sao_Paulo') as inicio_hoje,
      (((now() at time zone 'America/Sao_Paulo')::date + 1)::timestamp at time zone 'America/Sao_Paulo') as fim_hoje
  ),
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
  ),
  filtrada as (
    select * from fila
    where case nullif(trim(lower(coalesce(p_filtro, ''))), '')
      when 'vencidos' then ordem = 1
      when 'hoje' then ordem = 2
      when 'primeiros' then ordem = 3
      else true
    end
  ),
  pagina as (
    select
      id,
      entregador_id,
      dados_origem->>'NomeDriver' as nome_entregador,
      dados_origem->>'CanalPreferido' as canal_preferido,
      motivo,
      praca,
      prioridade,
      prioridade_atual,
      semana_entrada,
      ultima_semana,
      proximo_contato,
      responsavel_id,
      atribuido_em,
      visto_em,
      ultimo_contato_em,
      ultimo_contato_resultado,
      ultimo_acesso_em,
      aberto,
      etapa,
      ordem
    from filtrada
    order by ordem, proximo_contato, atribuido_em nulls first, id
    limit 10 offset (greatest(0, least(p_pagina, 100000)) * 10)
  )
  select jsonb_build_object(
    'vencidos', (select count(*)::int from fila where ordem = 1),
    'hoje', (select count(*)::int from fila where ordem = 2),
    'primeiros', (select count(*)::int from fila where ordem = 3),
    'total_filtrado', (select count(*)::int from filtrada),
    'atendidos_hoje', (
      select count(distinct t.caso_id)::int
      from public.contatos t cross join dia
      where t.autor_id = (select auth.uid())
        and t.criado_em >= dia.inicio_hoje
        and t.criado_em < dia.fim_hoje
    ),
    'casos', coalesce((select jsonb_agg(p order by p.ordem, p.proximo_contato, p.atribuido_em nulls first, p.id) from pagina p), '[]'::jsonb)
  );
$$;

revoke all on function
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.meu_dia(integer, text)
from public, anon;

grant execute on function
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.meu_dia(integer, text)
to authenticated;

notify pgrst, 'reload schema';
commit;
