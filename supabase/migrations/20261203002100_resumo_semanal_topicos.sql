-- Resumo semanal por tópicos relatados (Retenção + Novos cadastros),
-- visão individual do colaborador e listagem paginada de quem foi chamado na semana.
begin;

alter table public.contatos add column if not exists topico text;
alter table public.novos_entregadores_historico add column if not exists topico text;

create or replace function public.classificar_topico(
  p_topico text,
  p_resultado text,
  p_observacao text
)
returns text language plpgsql immutable set search_path = '' as $$
declare
  v_obs text;
begin
  if nullif(trim(coalesce(p_topico, '')), '') is not null then
    return trim(p_topico);
  end if;

  v_obs := lower(coalesce(p_observacao, ''));

  if v_obs ~ '(demanda|toca pouco|pouco pedido|pouca corrida|poucas entregas|valor baixo|taxa baixa|ganho|tarifa|sem pedido|movimento fraco|fraco de pedido|parado na rua)' then
    return 'Pouca demanda / baixos ganhos';
  elsif v_obs ~ '(moto|veiculo|veículo|bike|bicicleta|carro|oficina|mecanico|mecânico|quebrou|manutenc|manutenç|pneu|acidente|roub|batida|cnh)' then
    return 'Problema no veículo';
  elsif v_obs ~ '(app|aplicativo|cadastro|bloquei|bloquead|login|senha|documento|aprovac|aprovaç|suporte|bug|conta|selfie|facial|rejeicao|rejeição)' then
    return 'Problema no app / cadastro';
  elsif v_obs ~ '(doent|saude|saúde|medic|médic|hospital|viagem|viaj|famil|famíl|pessoal|ferias|férias|chuva|estudo|faculdade|sem tempo|ocupad)' then
    return 'Indisponibilidade / saúde / pessoal';
  elsif v_obs ~ '(outro emprego|trabalho fixo|clt|ifood|uber|99|rappi|lalamove|outra plataforma|mudou de cidade|desistiu|parou de rodar|nao vai rodar|não vai rodar)' then
    return 'Mudou de atividade / outra plataforma';
  elsif v_obs ~ '(primeira rota|1.? rota|vai comecar|vai começar|ativar|boas[- ]vindas|comecar a rodar|começar a rodar|baixar o app)' then
    return 'Aguardando 1ª rota / ativação';
  elsif coalesce(p_resultado, '') in ('Sem resposta', 'Número inválido') then
    return 'Sem retorno / não atendeu';
  elsif nullif(trim(v_obs), '') is not null then
    return 'Outro';
  end if;

  return null;
end
$$;

-- Atualiza registrar_contato para aceitar p_topico opcional (compatível com chamadas antigas de 7 args)
drop function if exists public.registrar_contato(text, text, text, text, text, date, text);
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
    or p_canal is null or p_canal not in ('WhatsApp','Ligação','Outro')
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

-- Atualiza registrar_contato_novo_entregador para aceitar p_topico opcional
drop function if exists public.registrar_contato_novo_entregador(text, text, text, text, text, date, text);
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
    or p_canal is null or p_canal not in ('WhatsApp','Ligação','Outro')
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

-- Resumo semanal unificado (Retenção + Novos cadastros) com insights por tópicos e visão por colaborador.
-- Colaborador comum vê apenas seus próprios dados; supervisor vê a equipe inteira ou filtra por colaborador.
create or replace function public.resumo_semanal_insights(
  p_semana date,
  p_autor uuid default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_papel text;
  v_autor uuid;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_inicio_ant timestamptz;
  v_resumo jsonb;
  v_topicos jsonb;
  v_por_colaborador jsonb;
begin
  select papel into v_papel from public.colaboradores where id = auth.uid();
  if v_papel is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_autor := case when v_papel = 'supervisor' then p_autor else auth.uid() end;
  v_inicio := (date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::timestamp at time zone 'America/Sao_Paulo');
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
      ct.criado_em
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where ct.criado_em >= v_inicio and ct.criado_em < v_fim
      and (v_autor is null or ct.autor_id = v_autor)

    union all

    select
      'novos'::text as origem,
      nh.novo_entregador_id as registro_id,
      coalesce(nullif(ne.nome, ''), ne.entregador_id) as entregador,
      nh.autor_id,
      nh.autor_nome,
      nh.tipo,
      nh.resultado,
      nh.observacao,
      public.classificar_topico(nh.topico, nh.resultado, nh.observacao) as topico,
      nh.criado_em
    from public.novos_entregadores_historico nh
    join public.novos_entregadores ne on ne.id = nh.novo_entregador_id
    where nh.criado_em >= v_inicio and nh.criado_em < v_fim
      and nh.tipo in ('contato', 'verificacao')
      and (v_autor is null or nh.autor_id = v_autor)
  ),
  anteriores as (
    select
      (select count(distinct ct.caso_id)::int
       from public.contatos ct
       where ct.criado_em >= v_inicio_ant and ct.criado_em < v_inicio
         and (v_autor is null or ct.autor_id = v_autor)) as retencao_anterior,
      (select count(distinct nh.novo_entregador_id)::int
       from public.novos_entregadores_historico nh
       where nh.criado_em >= v_inicio_ant and nh.criado_em < v_inicio
         and nh.tipo in ('contato', 'verificacao')
         and (v_autor is null or nh.autor_id = v_autor)) as novos_anterior
  ),
  resumo_calc as (
    select
      count(distinct registro_id) filter (where origem = 'retencao')::int as retencao_entregadores,
      count(*) filter (where origem = 'retencao')::int as retencao_contatos,
      count(distinct registro_id) filter (where origem = 'novos')::int as novos_entregadores,
      count(*) filter (where origem = 'novos' and tipo = 'contato')::int as novos_contatos,
      count(*) filter (where origem = 'novos' and tipo = 'verificacao')::int as novos_verificados,
      count(*) filter (where tipo = 'contato')::int as total_contatos,
      count(*) filter (where tipo = 'contato' and resultado in (
        'Respondeu', 'Solicitou retorno', 'Retornou à operação', 'Iniciou operação', 'Dúvida no app/cadastro'
      ))::int as responderam
    from eventos
  ),
  topicos_calc as (
    select
      e.topico,
      count(distinct e.origem || ':' || e.registro_id)::int as total,
      count(distinct e.registro_id) filter (where e.origem = 'retencao')::int as retencao,
      count(distinct e.registro_id) filter (where e.origem = 'novos')::int as novos,
      coalesce(
        (select jsonb_agg(ex) from (
          select
            e2.entregador,
            e2.autor_nome as autor,
            e2.origem,
            left(e2.observacao, 160) as observacao
          from eventos e2
          where e2.topico = e.topico and nullif(trim(coalesce(e2.observacao, '')), '') is not null
          order by e2.criado_em desc
          limit 3
        ) ex),
        '[]'::jsonb
      ) as exemplos
    from eventos e
    where e.topico is not null
    group by e.topico
  ),
  colab_base as (
    select
      e.autor_id as id,
      max(e.autor_nome) as nome,
      count(distinct e.registro_id) filter (where e.origem = 'retencao')::int as retencao_chamados,
      count(*) filter (where e.origem = 'retencao')::int as retencao_contatos,
      count(distinct e.registro_id) filter (where e.origem = 'novos')::int as novos_chamados,
      count(*) filter (where e.origem = 'novos' and e.tipo = 'verificacao')::int as novos_verificados,
      (count(distinct e.registro_id) filter (where e.origem = 'retencao')
       + count(distinct e.registro_id) filter (where e.origem = 'novos'))::int as total_chamados
    from eventos e
    group by e.autor_id
  ),
  colab_topicos as (
    select
      e.autor_id,
      jsonb_agg(jsonb_build_object('topico', t.topico, 'total', t.qtd) order by t.qtd desc, t.topico) as topicos
    from (
      select autor_id, topico, count(distinct origem || ':' || registro_id)::int as qtd
      from eventos
      where topico is not null
      group by autor_id, topico
    ) t
    join (select distinct autor_id from eventos) e on e.autor_id = t.autor_id
    group by e.autor_id
  )
  select
    jsonb_build_object(
      'retencao_entregadores', r.retencao_entregadores,
      'retencao_contatos', r.retencao_contatos,
      'novos_entregadores', r.novos_entregadores,
      'novos_contatos', r.novos_contatos,
      'novos_verificados', r.novos_verificados,
      'total_chamados', r.retencao_entregadores + r.novos_entregadores,
      'total_chamados_anterior', a.retencao_anterior + a.novos_anterior,
      'retencao_anterior', a.retencao_anterior,
      'novos_anterior', a.novos_anterior,
      'total_contatos', r.total_contatos,
      'responderam', r.responderam
    ),
    coalesce((select jsonb_agg(row_to_json(t) order by t.total desc, t.topico) from topicos_calc t), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', cb.id,
          'nome', cb.nome,
          'retencao_chamados', cb.retencao_chamados,
          'retencao_contatos', cb.retencao_contatos,
          'novos_chamados', cb.novos_chamados,
          'novos_verificados', cb.novos_verificados,
          'total_chamados', cb.total_chamados,
          'topicos', coalesce(ct.topicos, '[]'::jsonb)
        )
        order by cb.total_chamados desc, cb.nome
      )
      from colab_base cb
      left join colab_topicos ct on ct.autor_id = cb.id
    ), '[]'::jsonb)
  into v_resumo, v_topicos, v_por_colaborador
  from resumo_calc r, anteriores a;

  return jsonb_build_object(
    'resumo', v_resumo,
    'topicos', v_topicos,
    'por_colaborador', v_por_colaborador
  );
end
$$;

-- Listagem paginada (20 por página) de quem foi chamado na semana (Retenção + Novos cadastros)
create or replace function public.chamados_da_semana(
  p_semana date,
  p_autor uuid default null,
  p_origem text default 'todos',
  p_topico text default null,
  p_busca text default null,
  p_pagina integer default 0
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_papel text;
  v_autor uuid;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_pagina integer := greatest(0, coalesce(p_pagina, 0));
  v_limite integer := 20;
  v_busca text := lower(trim(coalesce(p_busca, '')));
  v_total integer;
  v_itens jsonb;
begin
  select papel into v_papel from public.colaboradores where id = auth.uid();
  if v_papel is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_autor := case when v_papel = 'supervisor' then p_autor else auth.uid() end;
  v_inicio := (date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::timestamp at time zone 'America/Sao_Paulo');
  v_fim := v_inicio + interval '7 days';

  with unificado as (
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
      and (v_autor is null or ct.autor_id = v_autor)
      and coalesce(p_origem, 'todos') in ('todos', 'retencao')

    union all

    select
      'novos'::text as origem,
      'N-' || nh.id::text as evento_id,
      nh.novo_entregador_id as registro_id,
      ne.entregador_id,
      coalesce(nullif(ne.nome, ''), ne.entregador_id) as nome,
      coalesce(nullif(ne.praca, ''), coalesce(ne.modal, '')) as praca,
      ne.etapa,
      ne.aberto,
      ne.ultimo_atendente_id as responsavel_id,
      coalesce(ne.data_cadastro::text, '') as semana_entrada,
      coalesce(ne.modal, '') as motivo,
      ''::text as prioridade,
      ne.proximo_contato,
      nh.autor_nome,
      nh.tipo,
      nh.canal,
      nh.resultado,
      public.classificar_topico(nh.topico, nh.resultado, nh.observacao) as topico,
      nh.observacao,
      nh.criado_em
    from public.novos_entregadores_historico nh
    join public.novos_entregadores ne on ne.id = nh.novo_entregador_id
    where nh.criado_em >= v_inicio and nh.criado_em < v_fim
      and nh.tipo in ('contato', 'verificacao')
      and (v_autor is null or nh.autor_id = v_autor)
      and coalesce(p_origem, 'todos') in ('todos', 'novos')
  ),
  filtrado as (
    select * from unificado
    where (nullif(trim(coalesce(p_topico, '')), '') is null or topico = trim(p_topico))
      and (v_busca = '' or lower(nome) like '%' || v_busca || '%'
           or lower(entregador_id) like '%' || v_busca || '%'
           or lower(coalesce(observacao, '')) like '%' || v_busca || '%'
           or lower(autor_nome) like '%' || v_busca || '%')
  ),
  paginado as (
    select * from filtrado
    order by criado_em desc, evento_id desc
    limit v_limite offset v_pagina * v_limite
  )
  select
    (select count(*)::int from filtrado),
    coalesce((select jsonb_agg(row_to_json(p)) from paginado p), '[]'::jsonb)
  into v_total, v_itens;

  return jsonb_build_object(
    'total', v_total,
    'pagina', v_pagina,
    'limite', v_limite,
    'itens', v_itens
  );
end
$$;

revoke all on function
  public.classificar_topico(text, text, text),
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.registrar_contato_novo_entregador(text, text, text, text, text, date, text, text),
  public.resumo_semanal_insights(date, uuid),
  public.chamados_da_semana(date, uuid, text, text, text, integer)
from public, anon;

grant execute on function
  public.classificar_topico(text, text, text),
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.registrar_contato_novo_entregador(text, text, text, text, text, date, text, text),
  public.resumo_semanal_insights(date, uuid),
  public.chamados_da_semana(date, uuid, text, text, text, integer)
to authenticated;

notify pgrst, 'reload schema';
commit;
