-- RBAC dinâmico (cargos + checklist de permissões + escopo de distribuição) e Equipes (1 líder + colaboradores)
-- com visualização "Minha equipe" (colegas enxergam casos uns dos outros em modo somente leitura).
--
-- IMPORTANTE: após rodar esta migração no SQL Editor do Supabase, promova o 1º Administrador Geral:
--   update public.colaboradores
--   set papel = 'admin_geral'
--   where id = (select id from auth.users where lower(email) = lower('SEU_EMAIL_AQUI'));
-- Todos os supervisores e analistas atuais mantêm 100% dos acessos operacionais/gestão existentes.
begin;

-- ============================================================================
-- 1. Tabelas de RBAC e Equipes
-- ============================================================================
create table if not exists public.permissoes (
  chave text primary key,
  grupo text not null,
  nome text not null,
  descricao text not null,
  ordem integer not null default 0,
  somente_admin boolean not null default false
);

create table if not exists public.cargos (
  codigo text primary key check (codigo ~ '^[a-z][a-z0-9_]{1,40}$'),
  nome text not null check (length(trim(nome)) between 2 and 60),
  descricao text not null default '' check (length(descricao) <= 240),
  escopo text not null default 'proprios' check (escopo in ('proprios', 'equipe', 'todos')),
  sistema boolean not null default false,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.cargo_permissoes (
  cargo_codigo text not null references public.cargos(codigo) on delete cascade,
  permissao_chave text not null references public.permissoes(chave) on delete cascade,
  primary key (cargo_codigo, permissao_chave)
);

create table if not exists public.equipes (
  id uuid primary key default gen_random_uuid(),
  nome text not null unique check (length(trim(nome)) between 2 and 80),
  descricao text not null default '' check (length(descricao) <= 240),
  lider_id uuid references public.colaboradores(id) on delete set null,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.equipe_membros (
  colaborador_id uuid primary key references public.colaboradores(id) on delete cascade,
  equipe_id uuid not null references public.equipes(id) on delete cascade,
  adicionado_em timestamptz not null default now()
);

create index if not exists equipe_membros_equipe_idx on public.equipe_membros(equipe_id);
create index if not exists equipes_lider_idx on public.equipes(lider_id);

-- ============================================================================
-- 2. Seed de permissões (espelha os acessos reais do sistema hoje)
-- ============================================================================
insert into public.permissoes (chave, grupo, nome, descricao, ordem, somente_admin) values
  -- Operação & Carteira
  ('meu_dia.ver', 'Operação & Carteira', 'Ver Meu dia', 'Acessa a fila pessoal diária (vencidos, hoje e 1ª tentativa).', 10, false),
  ('carteira.ver', 'Operação & Carteira', 'Ver Carteira e Retornos', 'Acessa as abas Carteira (Lista/Kanban) e Retornos programados.', 20, false),
  ('carteira.atender', 'Operação & Carteira', 'Atender e mover casos', 'Registra contatos, agenda retornos, move etapas, reabre casos e destaca entregadores.', 30, false),
  ('carteira.pegar_caso', 'Operação & Carteira', 'Pegar caso sem responsável', 'Permite puxar caso aberto sem responsável de entregador já atendido.', 40, false),
  ('carteira.ver_sem_responsavel', 'Operação & Carteira', 'Ver fila Sem responsável', 'Enxerga casos abertos que ainda não têm responsável atribuído.', 50, false),
  ('notificacoes.ver', 'Operação & Carteira', 'Ver Notificações', 'Acessa, marca como lida e limpa notificações de lotes e atualizações.', 60, false),
  ('resumo.proprio', 'Operação & Carteira', 'Ver Meu resumo', 'Acessa o painel individual semanal com gráficos e cópia de relatório.', 70, false),
  -- Minha Equipe
  ('equipe.ver', 'Equipe', 'Ver Minha equipe', 'Exibe o menu Minha equipe com colegas e visualização dos casos de toda a equipe.', 80, false),
  -- Distribuição & Movimentação
  ('distribuicao.ver', 'Distribuição & Lotes', 'Acessar Distribuir casos', 'Abre a tela de distribuição e visualiza a carga de casos da equipe.', 90, false),
  ('distribuicao.atribuir', 'Distribuição & Lotes', 'Distribuir e transferir lotes', 'Envia ou transfere até 50 casos por lote entre colaboradores no seu escopo.', 100, false),
  ('distribuicao.remover_responsavel', 'Distribuição & Lotes', 'Remover responsável', 'Devolve casos abertos para Sem responsável com auditoria.', 110, false),
  ('lotes.ver', 'Distribuição & Lotes', 'Ver Histórico de lotes', 'Consulta e filtra lotes enviados por colaborador, gestor e semana.', 120, false),
  ('lotes.remover_historico', 'Distribuição & Lotes', 'Remover lote do histórico', 'Faz remoção lógica de lote do histórico e avisa o destinatário.', 130, false),
  ('massa.mover', 'Distribuição & Lotes', 'Mover casos em massa', 'Usa a sub-aba Mover casos em massa (até 200 casos por operação).', 140, false),
  -- Gestão, Dashboards & Demandas
  ('dashboard.equipe', 'Gestão & Análises', 'Ver Dashboard gerencial', 'Acessa KPIs da operação, evolução da base, motivos relatados e desempenho.', 150, false),
  ('dashboard.ocultar_da_equipe', 'Gestão & Análises', 'Ocultar dos cards de operação', 'Não aparece na lista de atendimento do Dashboard nem na fila de carga (ex.: Analista/Admin).', 160, false),
  ('demandas.gerir', 'Gestão & Análises', 'Gerir Quadro de demandas', 'Cria, move, conclui e exclui demandas administrativas.', 170, false),
  -- Acessos & Contas
  ('acessos.aprovar', 'Acessos & Contas', 'Aprovar cadastros', 'Visualiza pedidos pendentes e libera acesso para novos colaboradores.', 180, false),
  ('acessos.gerir_papeis', 'Acessos & Contas', 'Alterar cargos de usuários', 'Altera o cargo de outros usuários ativos (exceto Administrador Geral).', 190, false),
  ('acessos.desativar_reativar', 'Acessos & Contas', 'Remover e reativar contas', 'Desativa contas (liberando casos) e reativa acessos em Acessos.', 200, false),
  -- Administração / RBAC
  ('rbac.admin', 'Administração (RBAC)', 'Administrar cargos e equipes', 'Acesso exclusivo do Administrador Geral para gerenciar cargos, permissões e equipes.', 210, true)
on conflict (chave) do update set
  grupo = excluded.grupo,
  nome = excluded.nome,
  descricao = excluded.descricao,
  ordem = excluded.ordem,
  somente_admin = excluded.somente_admin;

-- ============================================================================
-- 3. Seed dos cargos padrão (preservando acesso atual de todos os usuários)
-- ============================================================================
insert into public.cargos (codigo, nome, descricao, escopo, sistema) values
  ('admin_geral', 'Administrador Geral', 'Controle total da operação, cargos, permissões e equipes.', 'todos', true),
  ('supervisor', 'Supervisor', 'Gestão completa da operação, distribuição, dashboard e acessos.', 'todos', true),
  ('analista_dados', 'Analista de Dados', 'Acesso gerencial completo, sem aparecer nos cards operacionais.', 'todos', true),
  ('lider_equipe', 'Líder de Equipe', 'Acompanha dashboard e distribui casos dentro da própria equipe.', 'equipe', false),
  ('colaborador', 'Colaborador', 'Atende a própria carteira e acompanha os colegas em Minha equipe.', 'proprios', true)
on conflict (codigo) do nothing;

-- admin_geral recebe TODAS as permissões
insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
select 'admin_geral', chave from public.permissoes
on conflict do nothing;

-- supervisor recebe todas exceto rbac.admin e dashboard.ocultar_da_equipe
insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
select 'supervisor', chave from public.permissoes
where chave not in ('rbac.admin', 'dashboard.ocultar_da_equipe')
on conflict do nothing;

-- analista_dados recebe todas exceto rbac.admin (inclui dashboard.ocultar_da_equipe)
insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
select 'analista_dados', chave from public.permissoes
where chave <> 'rbac.admin'
on conflict do nothing;

-- lider_equipe (editável no painel RBAC)
insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
select 'lider_equipe', chave from public.permissoes
where chave in (
  'meu_dia.ver', 'carteira.ver', 'carteira.atender', 'carteira.pegar_caso', 'carteira.ver_sem_responsavel',
  'notificacoes.ver', 'resumo.proprio', 'equipe.ver',
  'distribuicao.ver', 'distribuicao.atribuir', 'distribuicao.remover_responsavel',
  'lotes.ver', 'dashboard.equipe'
)
on conflict do nothing;

-- colaborador
insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
select 'colaborador', chave from public.permissoes
where chave in (
  'meu_dia.ver', 'carteira.ver', 'carteira.atender', 'carteira.pegar_caso',
  'notificacoes.ver', 'resumo.proprio', 'equipe.ver'
)
on conflict do nothing;

-- Garante compatibilidade caso a migration 002800 (ativo) ainda não tenha rodado em algum ambiente
alter table public.colaboradores add column if not exists ativo boolean not null default true;
alter table public.colaboradores add column if not exists desativado_em timestamptz;

-- Substitui o CHECK fixo por FK para public.cargos
alter table public.colaboradores drop constraint if exists colaboradores_papel_check;
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'colaboradores_papel_fkey'
      and conrelid = 'public.colaboradores'::regclass
  ) then
    alter table public.colaboradores
      add constraint colaboradores_papel_fkey
      foreign key (papel) references public.cargos(codigo)
      on update cascade;
  end if;
end
$$;

-- ============================================================================
-- 4. Funções base de RBAC e Equipes
-- ============================================================================
create or replace function public.escopo_usuario()
returns text language sql stable security definer set search_path = '' as $$
  select g.escopo
  from public.colaboradores c
  join public.cargos g on g.codigo = c.papel
  where c.id = auth.uid() and c.ativo
$$;

create or replace function public.tem_permissao(p_chave text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = auth.uid()
      and c.ativo
      and (cp.permissao_chave = p_chave or cp.permissao_chave = 'rbac.admin')
  )
$$;

create or replace function public.e_admin_geral()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = auth.uid()
      and c.ativo
      and cp.permissao_chave = 'rbac.admin'
  )
$$;

create or replace function public.e_supervisor()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.escopo_usuario() = 'todos', false) or public.e_admin_geral()
$$;

create or replace function public.minha_equipe_id()
returns uuid language sql stable security definer set search_path = '' as $$
  select em.equipe_id
  from public.equipe_membros em
  join public.colaboradores c on c.id = em.colaborador_id
  where em.colaborador_id = auth.uid() and c.ativo
  limit 1
$$;

create or replace function public.mesma_equipe(p_colaborador_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_colaborador_id is not null and exists (
    select 1
    from public.equipe_membros eu
    join public.equipe_membros outro on outro.equipe_id = eu.equipe_id
    join public.colaboradores c on c.id = eu.colaborador_id
    where eu.colaborador_id = auth.uid()
      and c.ativo
      and outro.colaborador_id = p_colaborador_id
  )
$$;

create or replace function public.pode_ver_caso(p_responsavel_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.colaboradores where id = auth.uid() and ativo)
    and (
      p_responsavel_id = auth.uid()
      or public.e_supervisor()
      or (p_responsavel_id is null and public.tem_permissao('carteira.ver_sem_responsavel'))
      or (public.escopo_usuario() = 'equipe' and public.mesma_equipe(p_responsavel_id))
      or (public.tem_permissao('equipe.ver') and public.mesma_equipe(p_responsavel_id))
    )
$$;

create or replace function public.pode_editar_caso(p_responsavel_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.colaboradores where id = auth.uid() and ativo)
    and public.tem_permissao('carteira.atender')
    and (
      p_responsavel_id = auth.uid()
      or public.e_supervisor()
      or (public.escopo_usuario() = 'equipe' and public.mesma_equipe(p_responsavel_id))
    )
$$;

revoke all on function
  public.escopo_usuario(),
  public.tem_permissao(text),
  public.e_admin_geral(),
  public.e_supervisor(),
  public.minha_equipe_id(),
  public.mesma_equipe(uuid),
  public.pode_ver_caso(uuid),
  public.pode_editar_caso(uuid)
from public, anon;

grant execute on function
  public.escopo_usuario(),
  public.tem_permissao(text),
  public.e_admin_geral(),
  public.e_supervisor(),
  public.minha_equipe_id(),
  public.mesma_equipe(uuid),
  public.pode_ver_caso(uuid),
  public.pode_editar_caso(uuid)
to authenticated;

-- ============================================================================
-- 5. RLS das novas tabelas e atualização das policies existentes
-- ============================================================================
alter table public.permissoes enable row level security;
alter table public.cargos enable row level security;
alter table public.cargo_permissoes enable row level security;
alter table public.equipes enable row level security;
alter table public.equipe_membros enable row level security;

revoke all on public.permissoes, public.cargos, public.cargo_permissoes, public.equipes, public.equipe_membros from public, anon, authenticated;
grant select on public.permissoes, public.cargos, public.cargo_permissoes, public.equipes, public.equipe_membros to authenticated;

drop policy if exists ler_permissoes on public.permissoes;
create policy ler_permissoes on public.permissoes for select to authenticated
  using (exists (select 1 from public.colaboradores where id = (select auth.uid()) and ativo));

drop policy if exists ler_cargos on public.cargos;
create policy ler_cargos on public.cargos for select to authenticated
  using (exists (select 1 from public.colaboradores where id = (select auth.uid()) and ativo));

drop policy if exists ler_cargo_permissoes on public.cargo_permissoes;
create policy ler_cargo_permissoes on public.cargo_permissoes for select to authenticated
  using (exists (select 1 from public.colaboradores where id = (select auth.uid()) and ativo));

drop policy if exists ler_equipes on public.equipes;
create policy ler_equipes on public.equipes for select to authenticated
  using (
    (select public.e_supervisor())
    or id = (select public.minha_equipe_id())
  );

drop policy if exists ler_equipe_membros on public.equipe_membros;
create policy ler_equipe_membros on public.equipe_membros for select to authenticated
  using (
    (select public.e_supervisor())
    or equipe_id = (select public.minha_equipe_id())
  );

-- Atualiza leitura de colaboradores (permite ver colegas da própria equipe e telas de gestão)
drop policy if exists supervisor_le_equipe on public.colaboradores;
create policy supervisor_le_equipe on public.colaboradores for select to authenticated
  using (
    (select public.e_supervisor())
    or (select public.tem_permissao('acessos.aprovar'))
    or (select public.tem_permissao('acessos.gerir_papeis'))
    or (select public.tem_permissao('acessos.desativar_reativar'))
    or (select public.tem_permissao('distribuicao.ver'))
    or (select public.tem_permissao('dashboard.equipe'))
    or (select public.tem_permissao('lotes.ver'))
    or ((select public.tem_permissao('equipe.ver')) and (select public.mesma_equipe(id)))
  );

-- Atualiza leitura de casos para respeitar escopo + visualização "Minha equipe"
drop policy if exists acesso_carteira on public.casos;
create policy acesso_carteira on public.casos
  for select to authenticated using ((select public.pode_ver_caso(responsavel_id)));

-- Atualiza leitura de atribuições, lotes, remoções e demandas
drop policy if exists acesso_atribuicoes on public.atribuicoes;
create policy acesso_atribuicoes on public.atribuicoes
  for select to authenticated using (
    (select public.e_supervisor())
    or ((select public.escopo_usuario()) = 'equipe' and (select public.mesma_equipe(responsavel_id)))
  );

drop policy if exists ler_lotes on public.lotes_distribuicao;
create policy ler_lotes on public.lotes_distribuicao for select to authenticated
  using (
    responsavel_id = (select auth.uid())
    or (select public.e_supervisor())
    or ((select public.tem_permissao('lotes.ver')) and ((select public.mesma_equipe(responsavel_id)) or supervisor_id = (select auth.uid())))
  );

drop policy if exists supervisor_le_remocoes on public.remocoes_atribuicao;
create policy supervisor_le_remocoes on public.remocoes_atribuicao for select to authenticated
  using (
    (select public.e_supervisor())
    or ((select public.escopo_usuario()) = 'equipe' and (select public.mesma_equipe(responsavel_anterior_id)))
  );

do $$
begin
  if to_regclass('public.demandas_admin') is not null then
    drop policy if exists supervisor_le_demandas on public.demandas_admin;
    create policy supervisor_le_demandas on public.demandas_admin
      for select to authenticated using ((select public.tem_permissao('demandas.gerir')));
  end if;
end
$$;

-- ============================================================================
-- 6. Atualização das RPCs existentes para usar RBAC + escopo de equipe
-- ============================================================================

-- 6.1 Atendimento (somente responsável, líder da equipe com permissão ou escopo todos)
create or replace function public.mover_caso(p_id text, p_etapa text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_aberto boolean;
  v_responsavel_id uuid;
  v_reabrir boolean;
  v_ativo record;
  v_etapa_nome text;
begin
  if p_etapa is null or p_etapa not in ('novo','em_contato','aguardando') then
    raise exception 'Registre um contato para encerrar o caso';
  end if;

  select entregador_id, aberto, responsavel_id into v_entregador_id, v_aberto, v_responsavel_id
  from public.casos
  where id = p_id
  for update;

  if not found or not public.pode_editar_caso(v_responsavel_id) then
    raise exception 'Você não tem permissão para alterar este caso';
  end if;

  v_reabrir := not v_aberto;

  if v_reabrir then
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
    aberto = true,
    proximo_contato = case when v_reabrir then null else proximo_contato end
  where id = p_id;
exception when unique_violation then
  raise exception 'Este entregador já possui outro caso aberto na carteira.';
end
$$;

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
  v_responsavel_id uuid;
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

  select entregador_id, aberto, responsavel_id into v_entregador_id, v_aberto, v_responsavel_id
  from public.casos
  where id = p_id
  for update;

  if not found or not public.pode_editar_caso(v_responsavel_id) then
    raise exception 'Você não tem permissão para registrar atendimento neste caso';
  end if;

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

create or replace function public.alternar_destaque(p_id text, p_destaque boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_responsavel_id uuid;
begin
  select responsavel_id into v_responsavel_id from public.casos where id = p_id for update;
  if not found or not public.pode_editar_caso(v_responsavel_id) then
    raise exception 'Você não tem permissão para destacar este caso';
  end if;
  update public.casos
  set dados_origem = coalesce(dados_origem, '{}'::jsonb) || jsonb_build_object('Destaque', coalesce(p_destaque, false))
  where id = p_id;
  return coalesce(p_destaque, false);
end
$$;

-- Histórico completo unificado: permite leitura para colegas da mesma equipe
create or replace function public.historico_completo_entregador(p_caso_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_entregador_id text;
  v_responsavel_id uuid;
  v_evolucao jsonb;
  v_contatos jsonb;
  v_ciclos integer;
begin
  select entregador_id, responsavel_id into v_entregador_id, v_responsavel_id
  from public.casos
  where id = p_caso_id;

  if not found or not public.pode_ver_caso(v_responsavel_id) then
    raise exception 'Caso indisponível';
  end if;

  select count(*)::int into v_ciclos
  from public.casos
  where entregador_id = v_entregador_id;

  select coalesce(jsonb_agg(row_to_json(t) order by t.semana desc), '[]'::jsonb)
  into v_evolucao
  from (
    select distinct on (e.semana)
      e.caso_id, e.semana, e.prioridade, e.indicadores
    from public.evolucao_semanal e
    join public.casos c on c.id = e.caso_id
    where c.entregador_id = v_entregador_id
    order by e.semana desc, (e.caso_id = p_caso_id) desc, c.semana_entrada desc, e.caso_id desc
  ) t;

  select coalesce(jsonb_agg(row_to_json(t) order by t.criado_em desc, t.id desc), '[]'::jsonb)
  into v_contatos
  from (
    select
      ct.id, ct.caso_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      ct.canal, ct.resultado, ct.observacao, ct.criado_em, ct.retorno
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where c.entregador_id = v_entregador_id
  ) t;

  return jsonb_build_object(
    'entregador_id', v_entregador_id,
    'total_ciclos', v_ciclos,
    'evolucao', v_evolucao,
    'contatos', v_contatos
  );
end
$$;

-- Pegar caso aberto sem responsável respeita carteira.pegar_caso
create or replace function public.pegar_caso_aberto(p_caso_ativo_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_caso record;
begin
  if not public.tem_permissao('carteira.pegar_caso') then
    raise exception 'Seu cargo não permite puxar casos da fila sem responsável';
  end if;

  select id, entregador_id, aberto, responsavel_id
  into v_caso
  from public.casos
  where id = p_caso_ativo_id
  for update;

  if not found or not v_caso.aberto then
    raise exception 'Este caso não está mais aberto.';
  end if;

  if v_caso.responsavel_id is not null then
    raise exception 'Este caso já foi atribuído a outro colaborador.';
  end if;

  if not exists (
    select 1 from public.casos anterior
    where anterior.entregador_id = v_caso.entregador_id
      and anterior.responsavel_id = auth.uid()
      and anterior.id <> v_caso.id
  ) and not public.tem_permissao('carteira.ver_sem_responsavel') then
    raise exception 'Você só pode pegar casos sem responsável de entregadores que já estiveram na sua carteira.';
  end if;

  update public.casos
  set responsavel_id = auth.uid(),
      atribuido_em = now(),
      visto_em = now()
  where id = p_caso_ativo_id;

  insert into public.atribuicoes (caso_id, supervisor_id, responsavel_id)
  values (p_caso_ativo_id, auth.uid(), auth.uid());
end
$$;

-- 6.1b Resumo operacional do menu (retornos respeitam o escopo pessoal vs equipe vs todos)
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
              public.escopo_usuario() = 'todos'
              or (public.escopo_usuario() = 'equipe' and public.mesma_equipe(responsavel_id))
              or responsavel_id = auth.uid()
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
              public.escopo_usuario() = 'todos'
              or (public.escopo_usuario() = 'equipe' and public.mesma_equipe(responsavel_id))
              or responsavel_id = auth.uid()
            )),
          'semana', (select max(ultima_semana) from public.casos));
      $body$;
    $fn$;
  end if;
end
$$;

-- 6.2 Carga, distribuição e remoção (escopo equipe vs todos)
create or replace function public.carga_colaboradores()
returns table(id uuid, nome text, ativos bigint, retornos bigint, novos bigint)
language sql stable security definer set search_path = '' as $$
  select c.id, c.nome,
    count(k.id) filter (where k.aberto) as ativos,
    count(k.id) filter (where k.aberto and k.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date) as retornos,
    count(k.id) filter (where k.aberto and k.atribuido_em is not null and k.visto_em is null) as novos
  from public.colaboradores c
  left join public.casos k on k.responsavel_id = c.id
  where (public.tem_permissao('distribuicao.ver') or public.tem_permissao('dashboard.equipe') or public.e_supervisor())
    and c.ativo
    and not exists (
      select 1 from public.cargo_permissoes cp
      where cp.cargo_codigo = c.papel and cp.permissao_chave = 'dashboard.ocultar_da_equipe'
    )
    and (
      public.e_supervisor()
      or (public.escopo_usuario() = 'equipe' and public.mesma_equipe(c.id))
    )
  group by c.id, c.nome
  order by c.nome, c.id
$$;

create or replace function public.distribuir_lote(p_casos jsonb, p_responsavel uuid, p_titulo text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_lote uuid;
  v_aviso uuid;
  v_total integer;
  v_caso record;
  v_item jsonb;
  v_escopo text;
begin
  if not public.tem_permissao('distribuicao.atribuir') then
    raise exception 'Atribuição reservada a cargos com permissão de distribuição';
  end if;
  v_escopo := public.escopo_usuario();
  if jsonb_typeof(p_casos) is distinct from 'array' then raise exception 'Seleção inválida'; end if;
  v_total = jsonb_array_length(p_casos);
  if v_total not between 1 and 50 or nullif(trim(p_titulo), '') is null or length(trim(p_titulo)) > 120
    or not exists (
      select 1 from public.colaboradores c
      where c.id = p_responsavel and c.ativo
        and not exists (
          select 1 from public.cargo_permissoes cp
          where cp.cargo_codigo = c.papel and cp.permissao_chave = 'dashboard.ocultar_da_equipe'
        )
    )
    or (select count(distinct x->>'id') from jsonb_array_elements(p_casos) x) <> v_total
  then raise exception 'Selecione até 50 casos, um título e um colaborador ativo válido'; end if;

  if v_escopo = 'equipe' and not public.mesma_equipe(p_responsavel) then
    raise exception 'Seu cargo só permite distribuir casos para membros da sua equipe';
  end if;
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não permite distribuir casos';
  end if;

  perform 1 from public.casos where id in (select x->>'id' from jsonb_array_elements(p_casos) x) order by id for update;
  for v_item in select value from jsonb_array_elements(p_casos) loop
    select * into v_caso from public.casos where id = v_item->>'id';
    if not found or not v_caso.aberto or v_caso.responsavel_id = p_responsavel
      or not (v_item ? 'responsavel_id')
      or v_caso.responsavel_id is distinct from (v_item->>'responsavel_id')::uuid
    then raise exception 'Um caso mudou de responsável ou foi encerrado. Atualize a seleção e revise novamente.'; end if;

    if v_escopo = 'equipe' and not (
      public.mesma_equipe(v_caso.responsavel_id)
      or (v_caso.responsavel_id is null and public.tem_permissao('carteira.ver_sem_responsavel'))
    ) then
      raise exception 'Você só pode mover casos da sua equipe ou da fila Sem responsável.';
    end if;
  end loop;

  insert into public.lotes_distribuicao(titulo, supervisor_id, responsavel_id, quantidade)
    values (trim(p_titulo), auth.uid(), p_responsavel, v_total) returning id into v_lote;
  insert into public.lote_itens(lote_id, caso_id, anterior_id, semana_entrada, ultima_semana, prioridade)
    select v_lote, id, responsavel_id, semana_entrada, coalesce(ultima_semana, semana_entrada), coalesce(prioridade_atual, prioridade)
    from public.casos where id in (select x->>'id' from jsonb_array_elements(p_casos) x);
  update public.casos set responsavel_id = p_responsavel, atribuido_em = now(), visto_em = null
    where id in (select caso_id from public.lote_itens where lote_id = v_lote);
  insert into public.atribuicoes(caso_id, supervisor_id, responsavel_id)
    select caso_id, auth.uid(), p_responsavel from public.lote_itens where lote_id = v_lote;
  insert into public.novidades(destinatario_id, tipo, lote_id) values (p_responsavel, 'lote', v_lote) returning id into v_aviso;
  insert into public.novidade_itens select v_aviso, caso_id from public.lote_itens where lote_id = v_lote;
  return v_lote;
end
$$;

create or replace function public.remover_atribuicoes(p_casos jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  total integer;
  v_escopo text;
begin
  if not public.tem_permissao('distribuicao.remover_responsavel') then
    raise exception 'Operação reservada a cargos com permissão para remover responsável';
  end if;
  v_escopo := public.escopo_usuario();
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não permite remover responsáveis';
  end if;
  if jsonb_typeof(p_casos) is distinct from 'array' then raise exception 'Seleção inválida'; end if;
  if jsonb_array_length(p_casos) not between 1 and 50 then raise exception 'Selecione de 1 a 50 casos'; end if;

  perform 1 from public.casos
    where id in (select item->>'id' from jsonb_array_elements(p_casos) item)
    order by id for update;

  if v_escopo = 'equipe' and exists (
    select 1 from jsonb_array_elements(p_casos) item
    where not public.mesma_equipe((item->>'responsavel_id')::uuid)
  ) then
    raise exception 'Você só pode remover o responsável de casos da sua equipe.';
  end if;

  with removidos as (
    update public.casos c set responsavel_id = null, atribuido_em = null, visto_em = null
    from jsonb_array_elements(p_casos) item
    where c.id = item->>'id' and c.aberto and c.responsavel_id = (item->>'responsavel_id')::uuid
    returning c.id, (item->>'responsavel_id')::uuid as anterior
  )
  insert into public.remocoes_atribuicao(caso_id, responsavel_anterior_id, supervisor_id)
    select id, anterior, auth.uid() from removidos;
  get diagnostics total = row_count;
  if total <> jsonb_array_length(p_casos) then
    raise exception 'A seleção mudou. Atualize a fila e revise os responsáveis.';
  end if;
  return total;
end
$$;

create or replace function public.remover_lote_do_historico(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_resp uuid;
begin
  if not public.tem_permissao('lotes.remover_historico') then
    raise exception 'Ação reservada a cargos com permissão para remover lotes do histórico';
  end if;
  select responsavel_id into v_resp from public.lotes_distribuicao where id = p_id;
  if not found then
    raise exception 'Lote não encontrado';
  end if;
  if public.escopo_usuario() = 'equipe' and not public.mesma_equipe(v_resp) then
    raise exception 'Você só pode remover lotes da sua equipe';
  end if;

  update public.lotes_distribuicao
    set removido_do_historico_em = now(), removido_do_historico_por = auth.uid()
    where id = p_id and removido_do_historico_em is null;

  update public.novidades
    set lote_removido_em = now(),
        atualizado_em = clock_timestamp(),
        lida_em = null,
        removida_em = null
    where lote_id = p_id;
end
$$;

-- 6.3 Acessos, cargos e desativação/reativação
create or replace function public.pedidos_de_acesso()
returns table(id uuid, nome text, email text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.tem_permissao('acessos.aprovar') then
    raise exception 'Acesso reservado a quem aprova cadastros';
  end if;
  return query
    select u.id, coalesce(nullif(trim(u.raw_user_meta_data->>'nome'), ''), u.email)::text, u.email::text
    from auth.users u
    where u.email_confirmed_at is not null
      and not exists (select 1 from public.colaboradores c where c.id = u.id)
    order by u.created_at limit 100;
end
$$;

create or replace function public.aprovar_colaborador(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.tem_permissao('acessos.aprovar') then
    raise exception 'Acesso reservado a quem aprova cadastros';
  end if;
  insert into public.colaboradores(id, nome, papel)
  select u.id, left(coalesce(nullif(trim(u.raw_user_meta_data->>'nome'), ''), u.email), 150), 'colaborador'
  from auth.users u
  where u.id = p_id and u.email_confirmed_at is not null
  on conflict (id) do nothing;
end
$$;

create or replace function public.alterar_papel_colaborador(p_id uuid, p_papel text, p_papel_atual text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_novo_admin boolean;
  v_atual_admin boolean;
begin
  if not public.tem_permissao('acessos.gerir_papeis') then
    raise exception 'Alteração reservada a quem gerencia cargos';
  end if;
  if p_id is null or p_id = auth.uid() then
    raise exception 'Seu próprio cargo deve ser alterado por outro administrador';
  end if;
  if not exists (select 1 from public.cargos where codigo = p_papel) then
    raise exception 'Cargo inválido';
  end if;

  select exists (
    select 1 from public.cargo_permissoes where cargo_codigo = p_papel and permissao_chave = 'rbac.admin'
  ) into v_novo_admin;
  select exists (
    select 1 from public.cargo_permissoes where cargo_codigo = p_papel_atual and permissao_chave = 'rbac.admin'
  ) into v_atual_admin;

  if (v_novo_admin or v_atual_admin) and not public.e_admin_geral() then
    raise exception 'Somente o Administrador Geral pode atribuir ou alterar este cargo';
  end if;

  perform pg_advisory_xact_lock(421704);
  if not public.tem_permissao('acessos.gerir_papeis') then
    raise exception 'Sua permissão foi alterada';
  end if;

  update public.colaboradores set papel = p_papel
    where id = p_id and papel = p_papel_atual and papel <> p_papel;
  if not found then
    raise exception 'O cargo mudou. Atualize a lista e revise a alteração.';
  end if;

  if v_atual_admin and not v_novo_admin and not exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.ativo and cp.permissao_chave = 'rbac.admin'
  ) then
    raise exception 'O sistema precisa manter pelo menos 1 Administrador Geral ativo';
  end if;
end
$$;

create or replace function public.desativar_colaborador(
  p_id uuid,
  p_liberar_casos boolean default true
)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_liberados integer := 0;
  v_alvo_admin boolean;
begin
  if not public.tem_permissao('acessos.desativar_reativar') then
    raise exception 'Remoção reservada a quem gerencia contas';
  end if;
  if p_id is null or p_id = auth.uid() then
    raise exception 'Você não pode remover sua própria conta';
  end if;

  select exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.id = p_id and cp.permissao_chave = 'rbac.admin'
  ) into v_alvo_admin;

  if v_alvo_admin and not public.e_admin_geral() then
    raise exception 'Somente o Administrador Geral pode remover outro Administrador Geral';
  end if;

  perform pg_advisory_xact_lock(421704);
  update public.colaboradores
  set ativo = false, desativado_em = now()
  where id = p_id and ativo;

  if not found then
    raise exception 'Colaborador não encontrado ou já removido';
  end if;

  if v_alvo_admin and not exists (
    select 1 from public.colaboradores c
    join public.cargo_permissoes cp on cp.cargo_codigo = c.papel
    where c.ativo and cp.permissao_chave = 'rbac.admin'
  ) then
    raise exception 'O sistema precisa manter pelo menos 1 Administrador Geral ativo';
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

create or replace function public.reativar_colaborador(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.tem_permissao('acessos.desativar_reativar') then
    raise exception 'Reativação reservada a quem gerencia contas';
  end if;

  update public.colaboradores
  set ativo = true, desativado_em = null
  where id = p_id and not ativo;

  if not found then
    raise exception 'Conta não encontrada ou já está ativa';
  end if;
end
$$;

-- 6.4 Demandas administrativas (somente se a tabela já existir)
do $$
begin
  if to_regclass('public.demandas_admin') is not null then
    execute $fn$
      create or replace function public.criar_demanda_admin(
        p_titulo text,
        p_descricao text default '',
        p_prioridade text default 'media',
        p_prazo date default null,
        p_colaborador_id uuid default null,
        p_praca text default null
      )
      returns uuid language plpgsql security definer set search_path = '' as $body$
      declare v_id uuid;
      begin
        if not public.tem_permissao('demandas.gerir') then
          raise exception 'Acesso reservado a quem gerencia demandas';
        end if;
        if nullif(trim(coalesce(p_titulo, '')), '') is null or length(trim(p_titulo)) > 160 then
          raise exception 'Informe um título de até 160 caracteres';
        end if;
        if p_prioridade not in ('alta', 'media', 'baixa') then
          raise exception 'Prioridade inválida';
        end if;
        insert into public.demandas_admin(titulo, descricao, prioridade, prazo, colaborador_id, praca, criado_por)
        values (trim(p_titulo), left(trim(coalesce(p_descricao, '')), 2000), p_prioridade, p_prazo, p_colaborador_id, nullif(trim(coalesce(p_praca, '')), ''), auth.uid())
        returning id into v_id;
        return v_id;
      end $body$;

      create or replace function public.atualizar_demanda_admin(
        p_id uuid,
        p_status text default null,
        p_titulo text default null,
        p_descricao text default null,
        p_prioridade text default null,
        p_prazo date default null,
        p_colaborador_id uuid default null,
        p_praca text default null
      )
      returns void language plpgsql security definer set search_path = '' as $body$
      begin
        if not public.tem_permissao('demandas.gerir') then
          raise exception 'Acesso reservado a quem gerencia demandas';
        end if;
        if p_status is not null and p_status not in ('a_fazer', 'em_andamento', 'concluido') then
          raise exception 'Status inválido';
        end if;
        if p_prioridade is not null and p_prioridade not in ('alta', 'media', 'baixa') then
          raise exception 'Prioridade inválida';
        end if;
        update public.demandas_admin set
          status = coalesce(p_status, status),
          titulo = case when p_titulo is not null then left(trim(p_titulo), 160) else titulo end,
          descricao = case when p_descricao is not null then left(trim(p_descricao), 2000) else descricao end,
          prioridade = coalesce(p_prioridade, prioridade),
          prazo = coalesce(p_prazo, prazo),
          colaborador_id = coalesce(p_colaborador_id, colaborador_id),
          praca = coalesce(nullif(trim(coalesce(p_praca, '')), ''), praca),
          concluido_em = case when p_status = 'concluido' then coalesce(concluido_em, now())
                              when p_status in ('a_fazer', 'em_andamento') then null
                              else concluido_em end,
          atualizado_em = now()
        where id = p_id;
      end $body$;

      create or replace function public.excluir_demanda_admin(p_id uuid)
      returns void language plpgsql security definer set search_path = '' as $body$
      begin
        if not public.tem_permissao('demandas.gerir') then
          raise exception 'Acesso reservado a quem gerencia demandas';
        end if;
        delete from public.demandas_admin where id = p_id;
      end $body$;
    $fn$;
  end if;
end
$$;

-- 6.5 Dashboard gerencial respeitando dashboard.equipe, ocultar_da_equipe e escopo equipe/todos
create or replace function public.painel_atendimentos(
  p_semana date,
  p_autor uuid default null,
  p_praca text default null,
  p_prioridade text default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  inicio timestamptz;
  fim timestamptz;
  inicio_ant timestamptz;
  semana_iso text;
  sem_atual text;
  sem_ant text;
  v_escopo text;
begin
  if not public.tem_permissao('dashboard.equipe') then
    raise exception 'Acesso reservado à supervisão';
  end if;
  if p_semana is null or extract(isodow from p_semana) <> 1 then
    raise exception 'Selecione a segunda-feira da semana';
  end if;
  v_escopo := public.escopo_usuario();
  if v_escopo = 'proprios' then
    raise exception 'Seu cargo não possui escopo para visualizar o dashboard da equipe';
  end if;
  if v_escopo = 'equipe' and p_autor is not null and not public.mesma_equipe(p_autor) then
    raise exception 'Você só pode consultar membros da sua equipe';
  end if;

  inicio = p_semana::timestamp at time zone 'America/Sao_Paulo';
  fim = (p_semana + 7)::timestamp at time zone 'America/Sao_Paulo';
  inicio_ant = (p_semana - 7)::timestamp at time zone 'America/Sao_Paulo';

  semana_iso = to_char(p_semana + 3, 'IYYY-"W"IW');
  select s.semana into sem_atual from (
    select distinct semana from public.evolucao_semanal
    where semana <= semana_iso
    order by semana desc limit 1
  ) s;
  select s.semana into sem_ant from (
    select distinct semana from public.evolucao_semanal
    where sem_atual is not null and semana < sem_atual
    order by semana desc limit 1
  ) s;

  return (with equipe as (
    select c.id, c.nome, c.papel from public.colaboradores c
    where c.ativo
      and not exists (
        select 1 from public.cargo_permissoes cp
        where cp.cargo_codigo = c.papel and cp.permissao_chave = 'dashboard.ocultar_da_equipe'
      )
      and (v_escopo = 'todos' or public.mesma_equipe(c.id))
      and (p_autor is null or c.id = p_autor)
  ), recorte as (
    select id, responsavel_id, aberto, proximo_contato, atribuido_em, motivo, praca, etapa,
      semana_entrada, prioridade, prioridade_atual, visto_em,
      dados_origem->>'NomeDriver' as nome_entregador
    from public.casos
    where (p_praca is null or praca ilike '%' || p_praca || '%')
      and (p_prioridade is null or translate(lower(coalesce(prioridade_atual, prioridade)), 'éãç', 'eac') = p_prioridade)
      and (v_escopo = 'todos' or public.mesma_equipe(responsavel_id) or (responsavel_id is null and public.tem_permissao('carteira.ver_sem_responsavel')))
  ), contatos as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio and t.criado_em < fim
      and (v_escopo = 'todos' or public.mesma_equipe(t.autor_id))
      and (p_autor is null or t.autor_id = p_autor)
  ), contatos_ant as (
    select t.autor_id, t.caso_id, t.resultado from public.contatos t join recorte c on c.id = t.caso_id
    where t.criado_em >= inicio_ant and t.criado_em < inicio
      and (v_escopo = 'todos' or public.mesma_equipe(t.autor_id))
      and (p_autor is null or t.autor_id = p_autor)
  ), recebidos as (
    select a.responsavel_id, a.caso_id, a.criado_em, primeiro.criado_em as primeiro_em
    from public.atribuicoes a join recorte c on c.id = a.caso_id
    left join lateral (
      select t.criado_em from public.contatos t
      where t.caso_id = a.caso_id and t.autor_id = a.responsavel_id and t.criado_em >= a.criado_em and t.criado_em < fim
        and not exists(select 1 from public.atribuicoes posterior
          where posterior.caso_id = a.caso_id and posterior.id > a.id and posterior.criado_em <= t.criado_em)
      order by t.criado_em limit 1
    ) primeiro on true
    where a.criado_em >= inicio and a.criado_em < fim
      and (v_escopo = 'todos' or public.mesma_equipe(a.responsavel_id))
  ), fila as (
    select c.*, case when c.proximo_contato < (now() at time zone 'America/Sao_Paulo')::date then 'Vencido'
      when c.proximo_contato = (now() at time zone 'America/Sao_Paulo')::date then 'Hoje'
      else 'Sem tentativa' end as situacao
    from recorte c where c.aberto and c.responsavel_id is not null
      and (v_escopo = 'todos' or public.mesma_equipe(c.responsavel_id))
      and (c.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date
        or not exists(select 1 from public.contatos t
          where t.caso_id = c.id and t.autor_id = c.responsavel_id
            and (c.atribuido_em is null or t.criado_em >= c.atribuido_em)))
  ), base_comp as (
    select
      c.id,
      c.responsavel_id,
      (not (sh_ant > 0 or ped_ant > 0) and (sh_at > 0 or ped_at > 0)) as voltou_rodar,
      (p_at = 4 and p_ant < 4) as virou_monitoramento,
      ((sh_at > 0 or ped_at > 0) and ((p_at > p_ant) or (p_at = p_ant and (sh_at > sh_ant or (sh_at = sh_ant and ped_at > ped_ant))))) as melhorou,
      (p_at < 4 and ((p_at < p_ant) or (p_at = p_ant and (sh_at < sh_ant or (sh_at = sh_ant and ped_at < ped_ant))))) as piorou,
      exists(select 1 from public.contatos t where t.caso_id = c.id) as teve_contato
    from recorte c
    join public.evolucao_semanal ea on ea.caso_id = c.id and ea.semana = sem_atual
    join public.evolucao_semanal ep on ep.caso_id = c.id and ep.semana = sem_ant
    cross join lateral (
      select
        case when nullif(trim(replace(coalesce(ea.indicadores->>'horas_online', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ea.indicadores->>'horas_online', ',', '.'))::numeric else 0 end as sh_at,
        case when nullif(trim(replace(coalesce(ep.indicadores->>'horas_online', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ep.indicadores->>'horas_online', ',', '.'))::numeric else 0 end as sh_ant,
        case when nullif(trim(replace(coalesce(ea.indicadores->>'pedidos', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ea.indicadores->>'pedidos', ',', '.'))::numeric else 0 end as ped_at,
        case when nullif(trim(replace(coalesce(ep.indicadores->>'pedidos', ''), ',', '.')), '') ~ '^[0-9]+(\.[0-9]+)?$'
          then trim(replace(ep.indicadores->>'pedidos', ',', '.'))::numeric else 0 end as ped_ant,
        case translate(lower(coalesce(ea.prioridade, '')), 'éãç', 'eac')
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_at,
        case translate(lower(coalesce(ep.prioridade, '')), 'éãç', 'eac')
          when 'monitoramento' then 4 when 'media' then 3 when 'alta' then 2 when 'reativacao' then 1 else 0 end as p_ant
    ) m
    where sem_atual is not null and sem_ant is not null
      and (p_autor is null or c.responsavel_id = p_autor or exists(select 1 from public.contatos t where t.caso_id = c.id and t.autor_id = p_autor))
  )
  select jsonb_build_object(
    'equipe', coalesce((select jsonb_agg(jsonb_build_object(
      'id', e.id, 'nome', e.nome, 'papel', e.papel,
      'ativos_total', (select count(*) from recorte c where c.aberto and c.responsavel_id = e.id),
      'novos_nao_vistos', (select count(*) from recorte c where c.aberto and c.responsavel_id = e.id and c.atribuido_em is not null and c.visto_em is null),
      'recebidos', (select count(distinct caso_id) from recebidos where responsavel_id = e.id),
      'ainda_atribuidos', (select count(*) from recorte c
        where c.aberto and c.responsavel_id = e.id and c.atribuido_em >= inicio and c.atribuido_em < fim),
      'pendentes_na_carteira', (select count(*) from recorte c
        where c.aberto and c.responsavel_id = e.id and c.atribuido_em >= inicio and c.atribuido_em < fim
          and not exists(select 1 from public.contatos t
            where t.caso_id = c.id and t.autor_id = e.id and t.criado_em >= c.atribuido_em)),
      'sem_tentativa', (select count(*) from (select caso_id from recebidos where responsavel_id = e.id group by caso_id having count(primeiro_em) = 0) pendentes),
      'atendidos', (select count(distinct caso_id) from contatos where autor_id = e.id),
      'atendidos_anterior', (select count(distinct caso_id) from contatos_ant where autor_id = e.id),
      'tentativas', (select count(*) from contatos where autor_id = e.id),
      'mediana_horas', (select percentile_cont(0.5) within group(order by extract(epoch from primeiro_em - criado_em) / 3600) from recebidos where responsavel_id = e.id and primeiro_em is not null),
      'vencidos', (select count(*) from fila where responsavel_id = e.id and situacao = 'Vencido'),
      'hoje', (select count(*) from fila where responsavel_id = e.id and situacao = 'Hoje'),
      'voltaram_a_rodar', (select count(*) from base_comp b where b.voltou_rodar and b.responsavel_id = e.id),
      'melhoraram', (select count(*) from base_comp b where b.melhorou and b.responsavel_id = e.id),
      'resultados', coalesce((select jsonb_object_agg(resultado, total) from
        (select resultado, count(*) total from contatos where autor_id = e.id group by resultado) r), '{}'::jsonb)
    ) order by e.nome, e.id) from equipe e), '[]'::jsonb),
    'resumo_semana', jsonb_build_object(
      'atendidos', (select count(distinct caso_id) from contatos),
      'atendidos_anterior', (select count(distinct caso_id) from contatos_ant),
      'tentativas', (select count(*) from contatos),
      'tentativas_anterior', (select count(*) from contatos_ant),
      'responderam', (select count(*) from contatos where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação')),
      'declararam_retorno', (select count(*) from contatos where resultado = 'Retornou à operação'),
      'resultados', coalesce((select jsonb_object_agg(resultado, total) from
        (select resultado, count(*) total from contatos group by resultado) r), '{}'::jsonb)
    ),
    'comparativo_base', jsonb_build_object(
      'disponivel', (sem_atual is not null and sem_ant is not null),
      'semana_atual', sem_atual,
      'semana_anterior', sem_ant,
      'comparados', (select count(*) from base_comp),
      'voltaram_a_rodar', (select count(*) from base_comp where voltou_rodar),
      'voltaram_atendidos', (select count(*) from base_comp where voltou_rodar and teve_contato),
      'foram_monitoramento', (select count(*) from base_comp where virou_monitoramento),
      'melhoraram', (select count(*) from base_comp where melhorou),
      'pioraram', (select count(*) from base_comp where piorou)
    ),
    'fila', coalesce((select jsonb_agg(jsonb_build_object(
      'id', f.id, 'praca', f.praca, 'motivo', f.motivo, 'etapa', f.etapa, 'aberto', f.aberto,
      'responsavel_id', f.responsavel_id, 'responsavel', col.nome, 'semana_entrada', f.semana_entrada,
      'prioridade', f.prioridade, 'proximo_contato', f.proximo_contato, 'situacao', f.situacao,
      'nome_entregador', f.nome_entregador
    ) order by case f.situacao when 'Vencido' then 1 when 'Hoje' then 2 else 3 end, f.proximo_contato nulls last, f.id)
    from (select * from fila order by case situacao when 'Vencido' then 1 when 'Hoje' then 2 else 3 end, proximo_contato nulls last, id limit 20) f
    join public.colaboradores col on col.id = f.responsavel_id), '[]'::jsonb)
  ));
end
$$;

-- Resumo semanal por tópicos com suporte a escopo 'equipe' e 'todos'
create or replace function public.resumo_semanal_insights(
  p_semana date,
  p_autor uuid default null
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_pode_equipe boolean;
  v_autor uuid;
  v_segunda date;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_inicio_ant timestamptz;
  v_resumo jsonb;
  v_topicos jsonb;
  v_por_colaborador jsonb;
  v_por_dia jsonb;
  v_resultados jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_pode_equipe := public.tem_permissao('dashboard.equipe') and v_escopo in ('equipe', 'todos');
  v_autor := case
    when v_escopo = 'todos' and v_pode_equipe then p_autor
    when v_escopo = 'equipe' and v_pode_equipe then
      case when p_autor is not null and public.mesma_equipe(p_autor) then p_autor else null end
    else auth.uid()
  end;

  v_segunda := date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_inicio := (v_segunda::timestamp at time zone 'America/Sao_Paulo');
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
      ct.criado_em,
      (ct.criado_em at time zone 'America/Sao_Paulo')::date as dia_sp
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where ct.criado_em >= v_inicio and ct.criado_em < v_fim
      and (
        (v_autor is not null and ct.autor_id = v_autor)
        or (v_autor is null and (v_escopo = 'todos' or public.mesma_equipe(ct.autor_id)))
      )
  ),
  anteriores as (
    select
      (select count(distinct ct.caso_id)::int
       from public.contatos ct
       where ct.criado_em >= v_inicio_ant and ct.criado_em < v_inicio
         and (
           (v_autor is not null and ct.autor_id = v_autor)
           or (v_autor is null and (v_escopo = 'todos' or public.mesma_equipe(ct.autor_id)))
         )) as retencao_anterior
  ),
  resumo_calc as (
    select
      count(distinct registro_id)::int as retencao_entregadores,
      count(*)::int as retencao_contatos,
      count(*)::int as total_contatos,
      count(*) filter (where resultado in ('Respondeu', 'Solicitou retorno', 'Retornou à operação'))::int as responderam
    from eventos
  ),
  dias_serie as (
    select
      gs as idx,
      (v_segunda + gs) as dia,
      (array['Seg','Ter','Qua','Qui','Sex','Sáb','Dom'])[gs + 1] as rotulo
    from generate_series(0, 6) as gs
  ),
  dias_calc as (
    select
      d.idx, d.dia::text as dia, d.rotulo,
      count(e.registro_id)::int as contatos,
      count(distinct e.registro_id)::int as entregadores
    from dias_serie d
    left join eventos e on e.dia_sp = d.dia
    group by d.idx, d.dia, d.rotulo
  ),
  resultados_calc as (
    select resultado, count(*)::int as qtd
    from eventos
    group by resultado
  ),
  topicos_calc as (
    select
      e.topico,
      count(distinct e.registro_id)::int as total,
      count(distinct e.registro_id)::int as retencao,
      0::int as novos,
      coalesce(
        (select jsonb_agg(ex) from (
          select e2.entregador, e2.autor_nome as autor, e2.origem, left(e2.observacao, 160) as observacao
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
      e.autor_id as id, max(e.autor_nome) as nome,
      count(distinct e.registro_id)::int as retencao_chamados,
      count(*)::int as retencao_contatos,
      0::int as novos_chamados, 0::int as novos_verificados,
      count(distinct e.registro_id)::int as total_chamados
    from eventos e
    group by e.autor_id
  ),
  colab_topicos as (
    select
      t.autor_id,
      jsonb_agg(jsonb_build_object('topico', t.topico, 'total', t.qtd) order by t.qtd desc, t.topico) as topicos
    from (
      select autor_id, topico, count(distinct registro_id)::int as qtd
      from eventos where topico is not null
      group by autor_id, topico
    ) t
    group by t.autor_id
  )
  select
    jsonb_build_object(
      'retencao_entregadores', r.retencao_entregadores,
      'retencao_contatos', r.retencao_contatos,
      'novos_entregadores', 0, 'novos_contatos', 0, 'novos_verificados', 0,
      'total_chamados', r.retencao_entregadores,
      'total_chamados_anterior', a.retencao_anterior,
      'retencao_anterior', a.retencao_anterior,
      'novos_anterior', 0,
      'total_contatos', r.total_contatos,
      'responderam', r.responderam
    ),
    coalesce((select jsonb_agg(row_to_json(t) order by t.total desc, t.topico) from topicos_calc t), '[]'::jsonb),
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', cb.id, 'nome', cb.nome,
          'retencao_chamados', cb.retencao_chamados, 'retencao_contatos', cb.retencao_contatos,
          'novos_chamados', cb.novos_chamados, 'novos_verificados', cb.novos_verificados,
          'total_chamados', cb.total_chamados, 'topicos', coalesce(ct.topicos, '[]'::jsonb)
        ) order by cb.total_chamados desc, cb.nome
      )
      from colab_base cb left join colab_topicos ct on ct.autor_id = cb.id
    ), '[]'::jsonb),
    coalesce((select jsonb_agg(row_to_json(d) order by d.idx) from dias_calc d), '[]'::jsonb),
    coalesce((select jsonb_object_agg(resultado, qtd) from resultados_calc), '{}'::jsonb)
  into v_resumo, v_topicos, v_por_colaborador, v_por_dia, v_resultados
  from resumo_calc r, anteriores a;

  return jsonb_build_object(
    'resumo', v_resumo,
    'topicos', v_topicos,
    'por_colaborador', v_por_colaborador,
    'por_dia', v_por_dia,
    'resultados', v_resultados
  );
end
$$;

create or replace function public.chamados_da_semana(
  p_semana date,
  p_autor uuid default null,
  p_origem text default 'todos',
  p_topico text default null,
  p_busca text default null,
  p_pagina integer default 0,
  p_limite integer default 20
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_escopo text;
  v_pode_equipe boolean;
  v_autor uuid;
  v_segunda date;
  v_inicio timestamptz;
  v_fim timestamptz;
  v_busca text;
  v_lim integer;
  v_off integer;
  v_total integer;
  v_itens jsonb;
begin
  v_escopo := public.escopo_usuario();
  if v_escopo is null then raise exception 'Acesso restrito a colaboradores aprovados'; end if;

  v_pode_equipe := public.tem_permissao('dashboard.equipe') and v_escopo in ('equipe', 'todos');
  v_autor := case
    when v_escopo = 'todos' and v_pode_equipe then p_autor
    when v_escopo = 'equipe' and v_pode_equipe then
      case when p_autor is not null and public.mesma_equipe(p_autor) then p_autor else null end
    else auth.uid()
  end;

  v_segunda := date_trunc('week', coalesce(p_semana, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_inicio := (v_segunda::timestamp at time zone 'America/Sao_Paulo');
  v_fim := v_inicio + interval '7 days';
  v_busca := nullif(trim(coalesce(p_busca, '')), '');
  v_lim := greatest(1, least(coalesce(p_limite, 20), 50));
  v_off := greatest(0, coalesce(p_pagina, 0)) * v_lim;

  with filtrados as (
    select
      'retencao'::text as origem,
      ct.caso_id as registro_id,
      c.entregador_id,
      coalesce(nullif(c.dados_origem->>'NomeDriver', ''), c.entregador_id) as nome,
      c.praca,
      ct.autor_id,
      coalesce(col.nome, 'Colaborador') as autor_nome,
      ct.canal,
      ct.resultado,
      public.classificar_topico(ct.topico, ct.resultado, ct.observacao) as topico,
      ct.observacao,
      ct.criado_em,
      c.etapa
    from public.contatos ct
    join public.casos c on c.id = ct.caso_id
    left join public.colaboradores col on col.id = ct.autor_id
    where ct.criado_em >= v_inicio and ct.criado_em < v_fim
      and coalesce(p_origem, 'todos') in ('todos', 'retencao')
      and (
        (v_autor is not null and ct.autor_id = v_autor)
        or (v_autor is null and (v_escopo = 'todos' or public.mesma_equipe(ct.autor_id)))
      )
      and (nullif(trim(coalesce(p_topico, '')), '') is null or public.classificar_topico(ct.topico, ct.resultado, ct.observacao) = p_topico)
      and (v_busca is null
        or coalesce(c.dados_origem->>'NomeDriver', '') ilike '%' || v_busca || '%'
        or c.entregador_id ilike '%' || v_busca || '%'
        or c.id ilike '%' || v_busca || '%'
        or coalesce(ct.observacao, '') ilike '%' || v_busca || '%')
  )
  select
    (select count(*)::int from filtrados),
    coalesce((
      select jsonb_agg(row_to_json(pg) order by pg.criado_em desc)
      from (select * from filtrados order by criado_em desc limit v_lim offset v_off) pg
    ), '[]'::jsonb)
  into v_total, v_itens;

  return jsonb_build_object('total', coalesce(v_total, 0), 'itens', coalesce(v_itens, '[]'::jsonb));
end
$$;

-- ============================================================================
-- 7. Novas RPCs: meu_acesso, dados_minha_equipe e Painel RBAC (admin_geral)
-- ============================================================================
create or replace function public.meu_acesso()
returns jsonb language sql stable security definer set search_path = '' as $$
  select (
    select jsonb_build_object(
      'id', c.id,
      'nome', c.nome,
      'ativo', c.ativo,
      'papel', c.papel,
      'cargo_nome', g.nome,
      'escopo', g.escopo,
      'e_admin_geral', public.e_admin_geral(),
      'permissoes', coalesce((
        select jsonb_agg(cp.permissao_chave order by cp.permissao_chave)
        from public.cargo_permissoes cp
        where cp.cargo_codigo = c.papel
      ), '[]'::jsonb),
      'equipe', (
        select jsonb_build_object(
          'id', e.id,
          'nome', e.nome,
          'lider_id', e.lider_id,
          'lider_nome', l.nome,
          'e_lider', (e.lider_id = c.id)
        )
        from public.equipe_membros em
        join public.equipes e on e.id = em.equipe_id
        left join public.colaboradores l on l.id = e.lider_id
        where em.colaborador_id = c.id
        limit 1
      )
    )
    from public.colaboradores c
    join public.cargos g on g.codigo = c.papel
    where c.id = auth.uid()
  )
$$;

create or replace function public.dados_minha_equipe()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_equipe_id uuid;
  v_eq record;
begin
  if not public.tem_permissao('equipe.ver') then
    raise exception 'Seu cargo não possui acesso à aba Minha equipe';
  end if;

  v_equipe_id := public.minha_equipe_id();
  if v_equipe_id is null then
    return jsonb_build_object('equipe', null, 'membros', '[]'::jsonb);
  end if;

  select e.id, e.nome, e.descricao, e.lider_id, l.nome as lider_nome
  into v_eq
  from public.equipes e
  left join public.colaboradores l on l.id = e.lider_id
  where e.id = v_equipe_id;

  return jsonb_build_object(
    'equipe', jsonb_build_object(
      'id', v_eq.id,
      'nome', v_eq.nome,
      'descricao', v_eq.descricao,
      'lider_id', v_eq.lider_id,
      'lider_nome', v_eq.lider_nome
    ),
    'membros', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'nome', c.nome,
        'papel', c.papel,
        'cargo_nome', g.nome,
        'e_lider', (v_eq.lider_id = c.id),
        'ativos_total', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id),
        'retornos_pendentes', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id and k.proximo_contato <= (now() at time zone 'America/Sao_Paulo')::date),
        'novos_nao_vistos', (select count(*)::int from public.casos k where k.aberto and k.responsavel_id = c.id and k.atribuido_em is not null and k.visto_em is null)
      ) order by (v_eq.lider_id = c.id) desc, c.nome, c.id)
      from public.equipe_membros em
      join public.colaboradores c on c.id = em.colaborador_id and c.ativo
      join public.cargos g on g.codigo = c.papel
      where em.equipe_id = v_equipe_id
    ), '[]'::jsonb)
  );
end
$$;

create or replace function public.admin_listar_rbac()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
  end if;

  return jsonb_build_object(
    'permissoes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'chave', p.chave, 'grupo', p.grupo, 'nome', p.nome,
        'descricao', p.descricao, 'ordem', p.ordem, 'somente_admin', p.somente_admin
      ) order by p.ordem, p.chave)
      from public.permissoes p
    ), '[]'::jsonb),
    'cargos', coalesce((
      select jsonb_agg(jsonb_build_object(
        'codigo', g.codigo, 'nome', g.nome, 'descricao', g.descricao,
        'escopo', g.escopo, 'sistema', g.sistema,
        'permissoes', coalesce((
          select jsonb_agg(cp.permissao_chave order by cp.permissao_chave)
          from public.cargo_permissoes cp where cp.cargo_codigo = g.codigo
        ), '[]'::jsonb),
        'total_usuarios', (select count(*)::int from public.colaboradores c where c.papel = g.codigo and c.ativo)
      ) order by (g.codigo = 'admin_geral') desc, g.sistema desc, g.nome)
      from public.cargos g
    ), '[]'::jsonb),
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
    ), '[]'::jsonb)
  );
end
$$;

create or replace function public.salvar_cargo(
  p_codigo text,
  p_nome text,
  p_descricao text default '',
  p_escopo text default 'proprios',
  p_permissoes text[] default array[]::text[]
)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_cod text;
  v_nome text;
  v_perms text[];
begin
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
  end if;

  v_cod := lower(trim(coalesce(p_codigo, '')));
  v_nome := trim(coalesce(p_nome, ''));
  if v_cod !~ '^[a-z][a-z0-9_]{1,40}$' then
    raise exception 'Código do cargo inválido. Use letras minúsculas, números e underline (2 a 41 caracteres).';
  end if;
  if length(v_nome) not between 2 and 60 then
    raise exception 'Informe um nome de cargo entre 2 e 60 caracteres.';
  end if;
  if p_escopo not in ('proprios', 'equipe', 'todos') then
    raise exception 'Escopo inválido.';
  end if;

  if v_cod = 'admin_geral' and p_escopo <> 'todos' then
    raise exception 'O cargo Administrador Geral precisa manter escopo Todos.';
  end if;

  -- Somente admin_geral pode manter a permissão rbac.admin
  select coalesce(array_agg(distinct p.chave), array[]::text[])
  into v_perms
  from public.permissoes p
  where p.chave = any(coalesce(p_permissoes, array[]::text[]))
    and (not p.somente_admin or v_cod = 'admin_geral');

  if v_cod = 'admin_geral' and not ('rbac.admin' = any(v_perms)) then
    v_perms := array_append(v_perms, 'rbac.admin');
  end if;

  insert into public.cargos (codigo, nome, descricao, escopo, atualizado_em)
  values (v_cod, v_nome, left(trim(coalesce(p_descricao, '')), 240), p_escopo, now())
  on conflict (codigo) do update set
    nome = excluded.nome,
    descricao = excluded.descricao,
    escopo = excluded.escopo,
    atualizado_em = now();

  delete from public.cargo_permissoes where cargo_codigo = v_cod;
  if cardinality(v_perms) > 0 then
    insert into public.cargo_permissoes (cargo_codigo, permissao_chave)
    select v_cod, unnest(v_perms)
    on conflict do nothing;
  end if;

  return v_cod;
end
$$;

create or replace function public.excluir_cargo(p_codigo text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_sistema boolean;
begin
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
  end if;

  select sistema into v_sistema from public.cargos where codigo = p_codigo;
  if not found then
    raise exception 'Cargo não encontrado.';
  end if;
  if v_sistema then
    raise exception 'Cargos padrão do sistema não podem ser excluídos.';
  end if;
  if exists (select 1 from public.colaboradores where papel = p_codigo) then
    raise exception 'Há usuários vinculados a este cargo. Reatribua-os antes de excluir.';
  end if;

  delete from public.cargos where codigo = p_codigo;
end
$$;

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
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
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

  -- Garante membros ativos únicos e inclui o líder automaticamente dentro da equipe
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

  -- Se algum membro era líder de outra equipe, limpa lider_id lá antes de mover
  if cardinality(v_membros) > 0 then
    update public.equipes
    set lider_id = null, atualizado_em = now()
    where id <> v_id and lider_id = any(v_membros);
  end if;

  -- Remove quem saiu desta equipe
  delete from public.equipe_membros
  where equipe_id = v_id and not (colaborador_id = any(v_membros));

  -- Vincula/move os novos membros (1 equipe por colaborador)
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
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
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
  if not public.e_admin_geral() then
    raise exception 'Acesso exclusivo do Administrador Geral';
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

-- Permissões de execução
revoke all on function
  public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.alternar_destaque(text, boolean),
  public.historico_completo_entregador(text),
  public.pegar_caso_aberto(text),
  public.carga_colaboradores(),
  public.distribuir_lote(jsonb, uuid, text),
  public.remover_atribuicoes(jsonb),
  public.remover_lote_do_historico(uuid),
  public.pedidos_de_acesso(),
  public.aprovar_colaborador(uuid),
  public.alterar_papel_colaborador(uuid, text, text),
  public.desativar_colaborador(uuid, boolean),
  public.reativar_colaborador(uuid),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid),
  public.chamados_da_semana(date, uuid, text, text, text, integer, integer),
  public.meu_acesso(),
  public.dados_minha_equipe(),
  public.admin_listar_rbac(),
  public.salvar_cargo(text, text, text, text, text[]),
  public.excluir_cargo(text),
  public.salvar_equipe(uuid, text, text, uuid, uuid[]),
  public.excluir_equipe(uuid),
  public.definir_equipe_colaborador(uuid, uuid)
from public, anon;

grant execute on function
  public.mover_caso(text, text),
  public.registrar_contato(text, text, text, text, text, date, text, text),
  public.alternar_destaque(text, boolean),
  public.historico_completo_entregador(text),
  public.pegar_caso_aberto(text),
  public.carga_colaboradores(),
  public.distribuir_lote(jsonb, uuid, text),
  public.remover_atribuicoes(jsonb),
  public.remover_lote_do_historico(uuid),
  public.pedidos_de_acesso(),
  public.aprovar_colaborador(uuid),
  public.alterar_papel_colaborador(uuid, text, text),
  public.desativar_colaborador(uuid, boolean),
  public.reativar_colaborador(uuid),
  public.painel_atendimentos(date, uuid, text, text),
  public.resumo_semanal_insights(date, uuid),
  public.chamados_da_semana(date, uuid, text, text, text, integer, integer),
  public.meu_acesso(),
  public.dados_minha_equipe(),
  public.admin_listar_rbac(),
  public.salvar_cargo(text, text, text, text, text[]),
  public.excluir_cargo(text),
  public.salvar_equipe(uuid, text, text, uuid, uuid[]),
  public.excluir_equipe(uuid),
  public.definir_equipe_colaborador(uuid, uuid)
to authenticated;

-- Aviso de bootstrap do 1º Administrador Geral
do $$
declare
  v_qtd integer;
begin
  select count(*) into v_qtd from public.colaboradores where papel = 'admin_geral' and ativo;
  if v_qtd = 0 then
    raise notice 'ATENÇÃO: Nenhum Administrador Geral ativo encontrado. Promova o primeiro executando: update public.colaboradores set papel = ''admin_geral'' where id = (select id from auth.users where lower(email) = lower(''SEU_EMAIL_AQUI''));';
  else
    raise notice 'RBAC ativo: % Administrador(es) Geral(is) encontrado(s).', v_qtd;
  end if;
end
$$;

notify pgrst, 'reload schema';
commit;
