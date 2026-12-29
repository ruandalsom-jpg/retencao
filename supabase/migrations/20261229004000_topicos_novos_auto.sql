-- Adiciona detecção automática em classificar_topico() para os 3 novos tópicos relatados:
--   - Pedidos fora da sub
--   - Falta de promoções/incentivos
--   - Rotas acima do limite de km
begin;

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

  if v_obs ~ '(fora da sub|outra sub|fora da area|fora da área|fora da regiao|fora da região|subpraca|subpraça)' then
    return 'Pedidos fora da sub';
  elsif v_obs ~ '(promoc|promoç|incentiv|bonus|bônus|campanha|adicional|dinamic|dinâmic)' then
    return 'Falta de promoções/incentivos';
  elsif v_obs ~ '(limite de km|acima do km|km alto|km longo|muito km|quilometr|distancia|distância|rota longa|rotas longas|muito longe|corrida longa)' then
    return 'Rotas acima do limite de km';
  elsif v_obs ~ '(demanda|toca pouco|pouco pedido|pouca corrida|poucas entregas|valor baixo|taxa baixa|ganho|tarifa|sem pedido|movimento fraco|fraco de pedido|parado na rua)' then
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

revoke all on function public.classificar_topico(text, text, text) from public, anon;
grant execute on function public.classificar_topico(text, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
