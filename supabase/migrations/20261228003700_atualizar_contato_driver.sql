-- Edição auditada do telefone/contato do entregador por qualquer cargo com acesso de edição ao caso.
-- Armazena em dados_origem->>'CelularManual' para que sincronizações semanais do Power BI
-- nunca sobrescrevam o número corrigido pelo colaborador (mantendo o número original da base).
begin;

alter table public.eventos_caso
  drop constraint if exists eventos_caso_tipo_check;

alter table public.eventos_caso
  add constraint eventos_caso_tipo_check check (tipo in (
    'fechado_manual', 'recuperado_manual', 'saiu_monitoramento', 'saiu_base',
    'inativo_longo', 'reaberto_risco', 'reaberto_manual', 'movido_etapa',
    'atribuido', 'devolvido_limbo', 'telefone_atualizado'
  ));

create or replace function public.atualizar_contato_driver(
  p_id text,
  p_telefone text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_caso public.casos%rowtype;
  v_autor_nome text;
  v_digitos text;
  v_tel_norm text;
  v_tel_base text;
  v_tel_ant text;
  v_origem jsonb;
  v_reab_bloq date;
  v_ult_motivo text;
  v_motivo_ev text;
begin
  if auth.uid() is null then
    raise exception 'Faça login para alterar o contato';
  end if;

  select nome into v_autor_nome
  from public.colaboradores
  where id = auth.uid() and ativo;

  if v_autor_nome is null then
    raise exception 'Acesso restrito a colaboradores aprovados';
  end if;

  select * into v_caso
  from public.casos
  where id = p_id
  for update;

  if not found then
    raise exception 'Caso não encontrado';
  end if;

  if not (public.pode_editar_caso(v_caso.responsavel_id) or public.e_supervisor()) then
    raise exception 'Você não tem permissão para alterar o contato deste caso';
  end if;

  v_origem := coalesce(v_caso.dados_origem, '{}'::jsonb);
  v_tel_base := regexp_replace(coalesce(v_origem->>'Celular', ''), '[^0-9]', '', 'g');
  if length(v_tel_base) in (12, 13) and left(v_tel_base, 2) = '55' then
    v_tel_base := substr(v_tel_base, 3);
  end if;
  v_tel_ant := coalesce(nullif(v_origem->>'CelularManual', ''), nullif(v_tel_base, ''), '');
  v_reab_bloq := v_caso.reabertura_bloqueada_ate;

  v_digitos := regexp_replace(regexp_replace(coalesce(p_telefone, ''), '[^0-9]', '', 'g'), '^0+', '');

  if v_digitos = '' then
    -- Restaura o telefone original da base Power BI
    v_origem := v_origem - 'CelularManual' - 'CelularManualPor' - 'CelularManualPorNome' - 'CelularManualEm';
    v_tel_norm := null;
    v_motivo_ev := 'Contato restaurado para o número da base';
  else
    if v_digitos ~ '^55[0-9]{10,11}$' then
      v_tel_norm := substr(v_digitos, 3);
    elsif v_digitos ~ '^[0-9]{10,11}$' then
      v_tel_norm := v_digitos;
    else
      raise exception 'Informe um telefone válido com DDD (10 ou 11 dígitos)';
    end if;

    v_origem := v_origem || jsonb_build_object(
      'CelularManual', v_tel_norm,
      'CelularManualPor', auth.uid(),
      'CelularManualPorNome', v_autor_nome,
      'CelularManualEm', now()
    );

    v_motivo_ev := case
      when nullif(v_tel_ant, '') is null then 'Contato adicionado: ' || v_tel_norm
      else 'Contato alterado de ' || v_tel_ant || ' para ' || v_tel_norm
    end;

    -- Regra 2A: se o caso estava em quarentena por "Número inválido" e o número mudou, libera a quarentena
    if v_reab_bloq is not null and v_tel_norm is distinct from nullif(v_tel_ant, '') then
      select public.norm_texto(ev.motivo) into v_ult_motivo
      from public.eventos_caso ev
      where ev.caso_id = v_caso.id and ev.tipo = 'fechado_manual'
      order by ev.criado_em desc, ev.id desc
      limit 1;

      if v_ult_motivo like '%numero invalido%' then
        v_reab_bloq := null;
      end if;
    end if;
  end if;

  update public.casos
  set dados_origem = v_origem,
      reabertura_bloqueada_ate = v_reab_bloq
  where id = v_caso.id;

  insert into public.eventos_caso(caso_id, tipo, autor_id, motivo, detalhe)
  values (
    v_caso.id,
    'telefone_atualizado',
    auth.uid(),
    v_motivo_ev,
    jsonb_build_object(
      'telefone_anterior', nullif(v_tel_ant, ''),
      'telefone_novo', v_tel_norm,
      'restaurado_base', (v_tel_norm is null)
    )
  );

  return jsonb_build_object(
    'ok', true,
    'dados_origem', v_origem,
    'reabertura_bloqueada_ate', v_reab_bloq,
    'telefone_anterior', nullif(v_tel_ant, ''),
    'telefone_novo', v_tel_norm
  );
end
$$;

revoke all on function public.atualizar_contato_driver(text, text) from public, anon;
grant execute on function public.atualizar_contato_driver(text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
