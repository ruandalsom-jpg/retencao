import { PGlite } from '@electric-sql/pglite'
import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
const db=new PGlite()
await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
create schema auth; create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
grant usage on schema public,auth to authenticated,anon,service_role; grant execute on function auth.uid() to authenticated,anon,service_role;`)
const repo=new URL('../supabase/migrations/',import.meta.url)
for(const file of ['20261117000100_carteira.sql','20261117000200_importacoes.sql','20261117000300_crm.sql','20261117000400_permissoes.sql','20261117000500_processamento.sql','20261118000800_lotes_novidades.sql']) await db.exec(readFileSync(new URL(file,repo),'utf8'))
const supervisor='00000000-0000-4000-8000-000000000001',samuel='00000000-0000-4000-8000-000000000002',outro='00000000-0000-4000-8000-000000000003'
await db.exec(`insert into auth.users values('${supervisor}'),('${samuel}'),('${outro}');insert into public.colaboradores values('${supervisor}','Gestor','supervisor'),('${samuel}','Samuel','colaborador'),('${outro}','Outro','colaborador');
insert into casos(id,entregador_id,semana_entrada,praca,motivo,prioridade) values('C1','driver1','2026-W45','SP','Inatividade','Alta'),('C2','driver2','2026-W46','SP','Queda','Média');
insert into evolucao_semanal values('C1','2026-W46','Reativação','{}'),('C2','2026-W46','Alta','{}');`)
async function as(id){await db.exec(`reset role;set role authenticated;select set_config('request.jwt.claim.sub','${id}',false)`)}
async function query(sql,params=[]){return (await db.query(sql,params)).rows}
const casos=[{id:'C1',responsavel_id:null},{id:'C2',responsavel_id:null}]
await as(supervisor)
assert.equal((await query("select prioridade_atual from casos where id='C1'"))[0].prioridade_atual,'Reativação')
const lote=(await query('select distribuir_lote($1::jsonb,$2::uuid,$3) id',[JSON.stringify(casos),samuel,'W46 Alta']))[0].id
assert.equal((await query('select count(*)::int n from lote_itens'))[0].n,2)
await assert.rejects(query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify(casos),outro,'Seleção desatualizada']),/mudou/)
assert.equal((await query('select count(*)::int n from lotes_distribuicao'))[0].n,1)
await as(samuel)
assert.equal((await query('select count(*)::int n from casos'))[0].n,2)
assert.equal((await query('select count(*)::int n from novidades'))[0].n,1)
assert.equal((await query('select resumo_operacao() resumo'))[0].resumo.novos,2)
await query("select marcar_caso_visto('C1')")
assert.equal((await query('select resumo_operacao() resumo'))[0].resumo.novos,1)
await assert.rejects(query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify(casos),outro,'Proibido']),/supervisores/)
await assert.rejects(query("update casos set responsavel_id=$1",[outro]),/permission denied/)
await as(outro)
assert.equal((await query('select count(*)::int n from casos'))[0].n,0)
assert.equal((await query('select count(*)::int n from novidades'))[0].n,0)
assert.equal((await query('select count(*)::int n from lote_itens'))[0].n,0)
await db.exec(`reset role;insert into evolucao_semanal values('C1','2026-W47','Alta','{"pedidos":2}'),('C2','2026-W47','Média','{"pedidos":3}');`)
await as(samuel)
let aviso=(await query("select * from novidades where tipo='semana'"))[0]
assert.equal((await query('select count(*)::int n from novidade_itens where novidade_id=$1',[aviso.id]))[0].n,2)
await query('select marcar_novidade_lida($1,$2)',[aviso.id,aviso.atualizado_em.toISOString()])
await db.exec(`reset role;update evolucao_semanal set indicadores=indicadores where semana='2026-W47';`)
await as(samuel)
assert.ok((await query('select lida_em from novidades where id=$1',[aviso.id]))[0].lida_em)
await db.exec(`reset role;update evolucao_semanal set indicadores='{"pedidos":4}' where semana='2026-W47' and caso_id='C1';`)
await as(samuel)
await query('select marcar_novidade_lida($1,$2)',[aviso.id,aviso.atualizado_em.toISOString()])
assert.equal((await query('select lida_em from novidades where id=$1',[aviso.id]))[0].lida_em,null)
await db.exec(`reset role;update evolucao_semanal set prioridade='Monitoramento' where semana='2026-W46' and caso_id='C1';`)
await as(samuel)
assert.equal((await query("select prioridade_atual from casos where id='C1'"))[0].prioridade_atual,'Alta')
await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([{id:'C1',responsavel_id:samuel}]),outro,'Transferência'])
await as(samuel)
assert.equal((await query('select count(*)::int n from casos'))[0].n,1)
await as(outro)
assert.equal((await query('select resumo_operacao() resumo'))[0].resumo.novos,1)
console.log('PASS: migração, prioridade atual, lote auditado, conflito sem gravação parcial, RLS, leitura individual, importação idempotente, aviso consolidado, leitura concorrente e transferência.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261118001200_painel_atendimentos.sql',repo),'utf8'))
await db.exec(`update casos set proximo_contato=(now() at time zone 'America/Sao_Paulo')::date-1 where id='C2';
insert into contatos(caso_id,autor_id,resultado)
values ('C2','${samuel}','Respondeu'),('C2','${samuel}','Respondeu');`)
await as(samuel)
const fila=(await query('select meu_dia(0) fila'))[0].fila
assert.equal(fila.vencidos,1)
assert.deepEqual(fila.casos.map(c=>c.id),['C2'])
const painel="select painel_atendimentos(date_trunc('week',now() at time zone 'America/Sao_Paulo')::date,$1,null,null) dados"
await assert.rejects(query(painel,[samuel]),/supervisão/)
await as(supervisor)
const relatorio=(await query(painel,[samuel]))[0].dados
assert.equal(relatorio.equipe[0].recebidos,2)
assert.equal(relatorio.equipe[0].atendidos,1)
assert.equal(relatorio.equipe[0].tentativas,2)
assert.equal(relatorio.equipe[0].resultados.Respondeu,2)
assert.equal(relatorio.equipe[0].vencidos,1)
assert.equal(relatorio.equipe[0].sem_tentativa,1)
assert.ok(relatorio.equipe[0].mediana_horas>=0)
assert.deepEqual(relatorio.fila.map(c=>c.id),['C2'])
console.log('PASS: fila pessoal, isolamento, atribuições transferidas, tentativas e casos únicos.')
await db.exec('reset role')
for (const file of ['20261118000900_remover_atribuicoes.sql','20261118001300_atendimentos_carteira_atual.sql']) {
  await db.exec(readFileSync(new URL(file,repo),'utf8'))
}
await as(supervisor)
await query('select remover_atribuicoes($1::jsonb)',[JSON.stringify([{id:'C2',responsavel_id:samuel}])])
const aposRemocao=(await query(painel,[samuel]))[0].dados
assert.equal(aposRemocao.equipe[0].ainda_atribuidos,0)
assert.equal(aposRemocao.equipe[0].pendentes_na_carteira,0)
assert.equal(aposRemocao.equipe[0].recebidos,2)
assert.equal(aposRemocao.equipe[0].tentativas,2)
assert.equal(aposRemocao.fila.length,0)
console.log('PASS: remoção da carteira preserva o histórico semanal.')
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261123001400_resumo_administrativo.sql',repo),'utf8'))
await as(supervisor)
const resumoAdmin=(await query(painel,[null]))[0].dados
assert.equal(resumoAdmin.resumo_semana.atendidos,1)
assert.equal(resumoAdmin.resumo_semana.tentativas,2)
assert.equal(resumoAdmin.resumo_semana.responderam,2)
assert.equal(resumoAdmin.comparativo_base.disponivel,true)
assert.equal(resumoAdmin.comparativo_base.semana_atual,'2026-W47')
assert.equal(resumoAdmin.comparativo_base.semana_anterior,'2026-W46')
assert.equal(resumoAdmin.comparativo_base.voltaram_a_rodar,2)
assert.equal(resumoAdmin.comparativo_base.voltaram_atendidos,1)
assert.equal(resumoAdmin.comparativo_base.melhoraram,1)
assert.equal(resumoAdmin.comparativo_base.pioraram,1)
console.log('PASS: resumo administrativo, comparativo semanal da base e contadores por colaborador.')
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261201001500_reabrir_caso_encerrado.sql',repo),'utf8'))
await as(outro)
await query("select registrar_contato('C1','WhatsApp','Recusou','Encerrando caso','concluir',null,'encerrado')")
let casoC1=(await query("select etapa,aberto from casos where id='C1'"))[0]
assert.equal(casoC1.etapa,'encerrado')
assert.equal(casoC1.aberto,false)
await as(samuel)
await assert.rejects(query("select registrar_contato('C1','WhatsApp','Respondeu','Tentativa sem permissão','manter',null,'em_contato')"),/Caso indisponível/)
await as(outro)
await query("select registrar_contato('C1','WhatsApp','Respondeu','Reabrindo após novo retorno','manter',null,'em_contato')")
casoC1=(await query("select etapa,aberto from casos where id='C1'"))[0]
assert.equal(casoC1.etapa,'em_contato')
assert.equal(casoC1.aberto,true)
await query("select registrar_contato('C1','WhatsApp','Recusou','Fechando novamente','concluir',null,'encerrado')")
await query("select mover_caso('C1','aguardando')")
casoC1=(await query("select etapa,aberto from casos where id='C1'"))[0]
assert.equal(casoC1.etapa,'aguardando')
assert.equal(casoC1.aberto,true)
await query("select registrar_contato('C1','WhatsApp','Recusou','Fechando antes de novo caso','concluir',null,'encerrado')")
await db.exec("reset role; insert into casos(id,entregador_id,semana_entrada,praca,motivo,prioridade,responsavel_id) values('C1_NOVO','driver1','2026-W48','SP','Inatividade','Alta','"+outro+"');")
await as(outro)
await assert.rejects(query("select registrar_contato('C1','WhatsApp','Respondeu','Tentando reabrir com outro aberto','manter',null,'em_contato')"),/já possui outro caso aberto/)
await assert.rejects(query("select mover_caso('C1','em_contato')"),/já possui outro caso aberto/)
console.log('PASS: reabertura de caso encerrado via atendimento e mover_caso, permissão e proteção contra duplicidade de caso aberto.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261202001600_novos_entregadores.sql',repo),'utf8'))
const naoAprovado='00000000-0000-4000-8000-000000000099'
await db.exec(`insert into auth.users values('${naoAprovado}');`)
await db.exec(`set role service_role`)
const sincNovos=(await query('select sincronizar_novos_entregadores($1::jsonb) n',[JSON.stringify([
  {entregador_id:'NEW-DRIVER-1',nome:'Carlos Silva',praca:'São Paulo',subpraca:'Zona Sul',celular:'11999990000',modal:'Moto',data_cadastro:'2026-12-01',dados_origem:{Origem:'Cadastro Web'}},
  {entregador_id:'new-driver-2',nome:'Marina Costa',praca:'Fortaleza',celular:'85988887777',data_cadastro:'2026-12-02',dados_origem:{}},
])]))[0].n
assert.equal(sincNovos,2)
await db.exec(`reset role; insert into importacoes_semanais(semana,entregador_id,dados) values('2026-W48','new-driver-1','{"semana":"2026-W48","entregador_id":"new-driver-1","praca":"São Paulo","colunas":["2026-W48","new-driver-1","São Paulo","","Com produção","Monitoramento","6.5","0","0","11999990000","14","16","14","2","2.1","87.5","12.5"]}'::jsonb);`)
await as(naoAprovado)
assert.equal((await query('select count(*)::int n from novos_entregadores'))[0].n,0)
await assert.rejects(query("select verificar_novo_entregador('x',null)"),/aprovados/)
await as(samuel)
const listaNovos=await query("select id,entregador_id,nome,ultimo_atendente_nome from novos_entregadores order by entregador_id")
assert.equal(listaNovos.length,2)
const idN1=listaNovos[0].id
await query('select verificar_novo_entregador($1,$2)',[idN1,'Conferi documentos'])
let n1=(await query('select etapa,ultimo_atendente_nome,ultima_acao from novos_entregadores where id=$1',[idN1]))[0]
assert.equal(n1.ultimo_atendente_nome,'Samuel')
assert.equal(n1.ultima_acao,'Verificado')
await query('select alternar_destaque_novo_entregador($1,true)',[idN1])
await as(outro)
await query("select registrar_contato_novo_entregador($1,'WhatsApp','Boas-vindas enviadas','Mandou oi','manter',null,'em_contato')",[idN1])
n1=(await query('select etapa,aberto,ultimo_atendente_nome,ultima_acao,dados_origem from novos_entregadores where id=$1',[idN1]))[0]
assert.equal(n1.etapa,'em_contato')
assert.equal(n1.aberto,true)
assert.equal(n1.ultimo_atendente_nome,'Outro')
assert.equal(n1.ultima_acao,'Boas-vindas enviadas')
assert.equal(n1.dados_origem.Destaque,true)
await query("select mover_novo_entregador($1,'aguardando')",[idN1])
const histN1=await query('select autor_nome,tipo,resultado from novos_entregadores_historico where novo_entregador_id=$1 order by id',[idN1])
assert.equal(histN1.length,3)
assert.deepEqual(histN1.map(h=>[h.autor_nome,h.tipo]),[['Samuel','verificacao'],['Outro','contato'],['Outro','etapa']])
const prodBatch=await query('select * from status_producao_novos_entregadores($1::text[])',[['new-driver-1','new-driver-2']])
assert.equal(prodBatch.length,1)
assert.equal(prodBatch[0].entregador_id,'new-driver-1')
assert.equal(prodBatch[0].ja_rodou,true)
assert.equal(prodBatch[0].pedidos,'14')
const evolN1=await query("select * from evolucao_novo_entregador('NEW-DRIVER-1')")
assert.equal(evolN1.length,1)
assert.equal(evolN1[0].semana,'2026-W48')
await db.exec(`reset role; set role service_role`)
await query('select sincronizar_novos_entregadores($1::jsonb)',[JSON.stringify([
  {entregador_id:'new-driver-1',nome:'Carlos Silva Atualizado',praca:'São Paulo',dados_origem:{Origem:'Planilha v2'}},
])])
await as(samuel)
n1=(await query('select nome,etapa,ultimo_atendente_nome,dados_origem from novos_entregadores where id=$1',[idN1]))[0]
assert.equal(n1.nome,'Carlos Silva Atualizado')
assert.equal(n1.etapa,'aguardando')
assert.equal(n1.ultimo_atendente_nome,'Outro')
assert.equal(n1.dados_origem.Destaque,true)
console.log('PASS: novos entregadores (sincronização idempotente, fila compartilhada, último atendente, histórico completo, RLS e cruzamento Power BI).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261203001700_detalhe_caso_aberto_ativo.sql',repo),'utf8'))
await as(outro)
await assert.rejects(query("select mover_caso('C1','em_contato')"),/C1_NOVO.*Novos casos.*Outro/)
await assert.rejects(query("select registrar_contato('C1','WhatsApp','Respondeu','Tentando reabrir','manter',null,'em_contato')"),/C1_NOVO.*Novos casos.*Outro/)
const ativoC1=(await query("select caso_aberto_do_entregador('C1') dados"))[0].dados
assert.equal(ativoC1.id,'C1_NOVO')
assert.equal(ativoC1.responsavel_nome,'Outro')
assert.equal(ativoC1.pode_abrir,true)
console.log('PASS: mensagem detalhada de caso aberto ativo e consulta caso_aberto_do_entregador.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261203001800_historico_completo_entregador.sql',repo),'utf8'))
await db.exec("insert into evolucao_semanal values('C1_NOVO','2026-W48','Alta','{\"pedidos\":0}');")
await as(outro)
const histUnificado=(await query("select historico_completo_entregador('C1_NOVO') dados"))[0].dados
assert.equal(histUnificado.total_ciclos,2)
assert.equal(histUnificado.evolucao.length,3)
assert.equal(histUnificado.evolucao[0].semana,'2026-W48')
assert.equal(histUnificado.evolucao[2].caso_id,'C1')
assert.ok(histUnificado.contatos.length>=3)
assert.equal(histUnificado.contatos[0].autor_nome,'Outro')
assert.equal(histUnificado.contatos[0].caso_id,'C1')
await as(samuel)
await assert.rejects(query("select historico_completo_entregador('C1_NOVO')"),/Caso indisponível/)
console.log('PASS: histórico unificado do entregador entre ciclos (evolução semanal + contatos com autor + RLS).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261203001900_pegar_caso_aberto.sql',repo),'utf8'))
await db.exec("update casos set responsavel_id=null where id='C1_NOVO';")
await as(samuel)
await assert.rejects(query("select pegar_caso_aberto('C1_NOVO')"),/já passaram pela sua carteira/)
await as(outro)
await query("select pegar_caso_aberto('C1_NOVO')")
const pego=(await query("select responsavel_id,visto_em from casos where id='C1_NOVO'"))[0]
assert.equal(pego.responsavel_id,outro)
assert.ok(pego.visto_em)
await as(samuel)
await assert.rejects(query("select pegar_caso_aberto('C1_NOVO')"),/atribuído a outro colaborador/)
console.log('PASS: colaborador pode pegar caso aberto sem responsável de entregador que já atendeu, com proteção de carteira e concorrência.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261203002000_caso_unico_por_entregador.sql',repo),'utf8'))
// C1 e C1_NOVO (ambos driver1) devem ter sido mesclados no card original C1, agora aberto e com W48
const casosDriver1=await query("select id,aberto,etapa,responsavel_id,ultima_semana from casos where entregador_id='driver1'")
assert.equal(casosDriver1.length,1)
assert.equal(casosDriver1[0].id,'C1')
assert.equal(casosDriver1[0].aberto,true)
assert.equal(casosDriver1[0].responsavel_id,outro)
assert.equal(casosDriver1[0].ultima_semana,'2026-W48')
assert.equal((await query("select count(*)::int n from evolucao_semanal where caso_id='C1'"))[0].n,3)
// Encerra C1 e sincroniza semana W49 com Alta -> deve reabrir C1 sem criar duplicado
await as(outro)
await query("select registrar_contato('C1','WhatsApp','Recusou','Encerrado na W48','concluir',null,'encerrado')")
await db.exec(`reset role; set role service_role`)
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W49',JSON.stringify([
  {semana:'2026-W49',entregador_id:'driver1',nome_entregador:'Cleiton',praca:'SAO PAULO',colunas:['2026-W49','driver1','SAO PAULO','PERDIZES','Inatividade recente','Alta','0','0','1','11999990000','0','0','0','0','0','0','0']}
])])
await db.exec('reset role')
const aposReabertura=await query("select id,aberto,etapa,responsavel_id,ultima_semana,prioridade_atual from casos where entregador_id='driver1'")
assert.equal(aposReabertura.length,1)
assert.equal(aposReabertura[0].id,'C1')
assert.equal(aposReabertura[0].aberto,true)
assert.equal(aposReabertura[0].etapa,'novo')
assert.equal(aposReabertura[0].responsavel_id,outro)
assert.equal(aposReabertura[0].ultima_semana,'2026-W49')
assert.equal(aposReabertura[0].prioridade_atual,'Alta')
console.log('PASS: caso único por entregador (mesclagem de duplicados sem perda de histórico + reabertura automática do mesmo card na sincronização semanal).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261203002100_resumo_semanal_topicos.sql',repo),'utf8'))
await as(outro)
await query("select registrar_contato('C1','WhatsApp','Respondeu','Entregador relatou pouca demanda na região','manter',null,'em_contato',null)")
await query("select registrar_contato_novo_entregador($1,'WhatsApp','Dúvida no app/cadastro','Erro no login do aplicativo','manter',null,'em_contato','Problema no app / cadastro')",[idN1])
const insightsOutro=(await query("select resumo_semanal_insights((now() at time zone 'America/Sao_Paulo')::date, null) d"))[0].d
assert.equal(insightsOutro.resumo.retencao_entregadores,1)
assert.equal(insightsOutro.resumo.novos_entregadores,1)
assert.equal(insightsOutro.resumo.total_chamados,2)
assert.ok(insightsOutro.topicos.some(t=>t.topico==='Pouca demanda / baixos ganhos'))
assert.ok(insightsOutro.topicos.some(t=>t.topico==='Problema no app / cadastro'))
// Colaborador comum só vê seus próprios dados mesmo se passar outro autor
const insightsOutroTentandoSamuel=(await query("select resumo_semanal_insights((now() at time zone 'America/Sao_Paulo')::date, $1) d",[samuel]))[0].d
assert.equal(insightsOutroTentandoSamuel.por_colaborador.length,1)
assert.equal(insightsOutroTentandoSamuel.por_colaborador[0].id,outro)
const chamadosOutro=(await query("select chamados_da_semana((now() at time zone 'America/Sao_Paulo')::date, null, 'todos', 'Pouca demanda / baixos ganhos', null, 0) d"))[0].d
assert.equal(chamadosOutro.total,1)
assert.equal(chamadosOutro.itens[0].origem,'retencao')
await as(supervisor)
const insightsSup=(await query("select resumo_semanal_insights((now() at time zone 'America/Sao_Paulo')::date, null) d"))[0].d
assert.ok(insightsSup.por_colaborador.length>=2)
const chamadosNovos=(await query("select chamados_da_semana((now() at time zone 'America/Sao_Paulo')::date, null, 'novos', null, null, 0) d"))[0].d
assert.ok(chamadosNovos.total>=2)
console.log('PASS: resumo semanal por tópicos (detecção automática + explícito), visão individual isolada do colaborador e listagem paginada (Retenção + Novos cadastros).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261209002200_demandas_admin.sql',repo),'utf8'))
await as(samuel)
await assert.rejects(query("select criar_demanda_admin('Teste bloqueado')"),/supervisores/)
await as(supervisor)
const idDemanda=(await query("select criar_demanda_admin('Rebalancear carteira SP','Mover 25 casos do Samuel','alta','2026-12-12',$1,'São Paulo') id",[samuel]))[0].id
assert.ok(idDemanda)
await query("select atualizar_demanda_admin($1,'em_andamento')",[idDemanda])
let dRow=(await query("select status,concluido_em from demandas_admin where id=$1",[idDemanda]))[0]
assert.equal(dRow.status,'em_andamento')
assert.equal(dRow.concluido_em,null)
await query("select atualizar_demanda_admin($1,'concluido')",[idDemanda])
dRow=(await query("select status,concluido_em from demandas_admin where id=$1",[idDemanda]))[0]
assert.equal(dRow.status,'concluido')
assert.ok(dRow.concluido_em)
await as(samuel)
assert.equal((await query('select count(*)::int n from demandas_admin'))[0].n,0)
await as(supervisor)
await query("select excluir_demanda_admin($1)",[idDemanda])
assert.equal((await query('select count(*)::int n from demandas_admin'))[0].n,0)
console.log('PASS: quadro de demandas do supervisor (criação, movimentação, conclusão, exclusão e isolamento RLS).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261216002300_faixas_novos_entregadores.sql',repo),'utf8'))
await as(samuel)
const prodComData=await query('select * from status_producao_novos_entregadores($1::text[])',[['new-driver-1']])
assert.equal(prodComData.length,1)
assert.equal(prodComData[0].ja_rodou,true)
assert.equal(prodComData[0].ultima_producao,'2026-W48')
console.log('PASS: status_producao_novos_entregadores retorna ultima_producao para tag Rodando.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261216002400_canal_telegram.sql',repo),'utf8'))
await as(outro)
await query("select registrar_contato('C1','Telegram','Respondeu','Contato via Telegram','manter',null,'em_contato',null)")
await query("select registrar_contato_novo_entregador($1,'Telegram','Boas-vindas enviadas','Oi no Telegram','manter',null,'em_contato',null)",[idN1])
console.log('PASS: canal Telegram aceito em Retenção e Novos Entregadores.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261218002600_analista_dados_e_evolucao_semana.sql',repo),'utf8'))
const analista='00000000-0000-4000-8000-000000000077'
await db.exec(`insert into auth.users values('${analista}'); insert into public.colaboradores values('${analista}','Analista BI','colaborador');`)
await as(supervisor)
await query("select alterar_papel_colaborador($1,'analista_dados','colaborador')",[analista])
await as(analista)
// Analista de Dados tem permissão de supervisor no painel_atendimentos, mas não aparece na lista de equipe
const dashW47=(await query("select painel_atendimentos('2026-11-16'::date, null, null, null) dados"))[0].dados
assert.equal(dashW47.comparativo_base.semana_atual,'2026-W47')
assert.equal(dashW47.comparativo_base.semana_anterior,'2026-W46')
assert.ok(!dashW47.equipe.some(e=>e.id===analista))
console.log('PASS: papel Analista de Dados (acesso de supervisor sem aparecer no dashboard) e evolução da base sincronizada com a semana selecionada.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261218002700_resumo_colaborador_graficos.sql',repo),'utf8'))
await as(outro)
const resColab=(await query("select resumo_semanal_insights((now() at time zone 'America/Sao_Paulo')::date, null) d"))[0].d
assert.equal(resColab.por_dia.length,7)
assert.ok(resColab.por_dia.some(d=>d.contatos>0))
assert.ok(Object.keys(resColab.resultados).length>0)
console.log('PASS: resumo individual do colaborador retorna ritmo diário (7 dias) e quebra por resultado.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261218002800_remover_colaborador.sql',repo),'utf8'))
await as(supervisor)
const liberados=(await query('select desativar_colaborador($1, true) n',[outro]))[0].n
assert.equal(liberados,1)
await as(outro)
assert.equal((await query('select count(*)::int n from casos'))[0].n,0)
await as(supervisor)
assert.ok(!(await query('select * from carga_colaboradores()')).some(c=>c.id===outro))
await query('select reativar_colaborador($1)',[outro])
assert.ok((await query('select * from carga_colaboradores()')).some(c=>c.id===outro))
console.log('PASS: remoção (desativação) segura de colaborador libera casos abertos, bloqueia RLS e permite reativação.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228002900_rbac_e_equipes.sql',repo),'utf8'))
const adminGeral='00000000-0000-4000-8000-000000000090'
const liderA='00000000-0000-4000-8000-000000000091'
const colabA='00000000-0000-4000-8000-000000000092'
const colabB='00000000-0000-4000-8000-000000000093'
await db.exec(`
  insert into auth.users values('${adminGeral}'),('${liderA}'),('${colabA}'),('${colabB}');
  insert into public.colaboradores(id,nome,papel) values
    ('${adminGeral}','Admin Geral','admin_geral'),
    ('${liderA}','Líder Alpha','lider_equipe'),
    ('${colabA}','Membro Alpha','colaborador'),
    ('${colabB}','Membro Beta','colaborador');
  insert into public.casos(id,entregador_id,semana_entrada,praca,motivo,prioridade,responsavel_id) values
    ('RBAC-A1','drv-rbac-a1','2026-W47','SP','Inatividade recente','Alta','${colabA}'),
    ('RBAC-B1','drv-rbac-b1','2026-W47','RJ','Inatividade recente','Alta','${colabB}'),
    ('RBAC-L1','drv-rbac-l1','2026-W47','SP','Queda moderada','Média',null);
  insert into public.evolucao_semanal(caso_id,semana,prioridade,indicadores) values
    ('RBAC-A1','2026-W47','Alta','{"horas_online":"0","pedidos":"0"}'),
    ('RBAC-B1','2026-W47','Alta','{"horas_online":"0","pedidos":"0"}');
`)
// Supervisor comum NÃO acessa painel RBAC nem pode promover para admin_geral
await as(supervisor)
await assert.rejects(query('select admin_listar_rbac()'),/Administrador Geral/)
await assert.rejects(query("select salvar_cargo('hack','Hack','','todos',array['rbac.admin'])"),/Administrador Geral/)
await assert.rejects(query("select alterar_papel_colaborador($1,'admin_geral','colaborador')",[colabB]),/Administrador Geral/)
await assert.rejects(query("select desativar_colaborador($1,true)",[adminGeral]),/Administrador Geral/)
// Admin Geral cria cargo customizado e monta 2 equipes
await as(adminGeral)
const listaRbac=(await query('select admin_listar_rbac() d'))[0].d
assert.ok(listaRbac.permissoes.length>=20)
assert.ok(listaRbac.cargos.some(c=>c.codigo==='admin_geral'))
await query("select salvar_cargo('coord_reg','Coordenador Regional','Teste','equipe',array['carteira.ver','equipe.ver','dashboard.equipe','rbac.admin'])")
const coordPerms=(await query("select array_agg(permissao_chave) p from cargo_permissoes where cargo_codigo='coord_reg'"))[0].p
assert.ok(!coordPerms.includes('rbac.admin'))
await assert.rejects(query("select excluir_cargo('supervisor')"),/sistema/)
const eqAlpha=(await query("select salvar_equipe(null,'Equipe Alpha','SP',$1,array[$2]::uuid[]) id",[liderA,colabA]))[0].id
await query("select salvar_equipe(null,'Equipe Beta','RJ',null,array[$1]::uuid[])",[colabB])
// Colaborador Alpha vê colega Alpha via Minha Equipe (mas NÃO vê Beta e NÃO edita caso de outro)
await as(colabA)
const infoEqA=(await query('select dados_minha_equipe() d'))[0].d
assert.equal(infoEqA.equipe.nome,'Equipe Alpha')
assert.equal(infoEqA.membros.length,2)
await as(liderA)
const visiveisLiderA=(await query("select id from casos where id in ('RBAC-A1','RBAC-B1','RBAC-L1') order by id")).map(r=>r.id)
assert.deepEqual(visiveisLiderA,['RBAC-A1','RBAC-L1'])
const cargaLiderA=(await query('select id from carga_colaboradores()')).map(r=>r.id)
assert.ok(cargaLiderA.includes(colabA)&&cargaLiderA.includes(liderA)&&!cargaLiderA.includes(colabB))
await assert.rejects(query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([{id:'RBAC-L1',responsavel_id:null}]),colabB,'Fora da equipe']),/sua equipe/)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([{id:'RBAC-L1',responsavel_id:null}]),colabA,'Dentro da equipe'])
// Colega da mesma equipe consegue VER caso do outro em Minha equipe (somente leitura)
await as(adminGeral)
await query("select definir_equipe_colaborador($1,$2)",[samuel,eqAlpha])
await as(samuel)
const casosVistosSamuel=(await query("select id from casos where id in ('RBAC-A1','RBAC-B1')")).map(r=>r.id)
assert.deepEqual(casosVistosSamuel,['RBAC-A1'])
const histA1=(await query("select historico_completo_entregador('RBAC-A1') d"))[0].d
assert.equal(histA1.evolucao.length,1)
await assert.rejects(query("select mover_caso('RBAC-A1','em_contato')"),/permissão/)
await assert.rejects(query("select registrar_contato('RBAC-A1','WhatsApp','Respondeu','Teste','manter',null,'em_contato',null)"),/permissão/)
await assert.rejects(query("select alternar_destaque('RBAC-A1',true)"),/permissão/)
// Exclusão de cargo customizado sem usuários
await as(adminGeral)
await query("select excluir_cargo('coord_reg')")
// Proteção contra remover rbac.admin do admin_geral
await query("select salvar_cargo('admin_geral','Administrador Geral','Total','todos',array[]::text[])")
assert.equal((await query('select e_admin_geral() ok'))[0].ok,true)
console.log('PASS: RBAC dinâmico (cargos, checklist sem escalonamento, trava admin_geral), Equipes (1 líder + colaboradores), Minha equipe (leitura compartilhada sem edição) e escopo equipe na distribuição.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003000_otimizar_rls_rbac.sql',repo),'utf8'))
await as(adminGeral)
const plano=(await query('explain select count(*) from public.casos')).map(r=>r['QUERY PLAN']).join('\n')
assert.ok(plano.includes('InitPlan'), 'Esperado InitPlan no plano RLS de casos')
assert.ok(!plano.includes('pode_ver_caso'), 'Não deve chamar pode_ver_caso por linha')
// Garante que isolamento de equipe segue idêntico após otimização
await as(samuel)
assert.deepEqual((await query("select id from casos where id in ('RBAC-A1','RBAC-B1')")).map(r=>r.id),['RBAC-A1'])
await as(liderA)
assert.deepEqual((await query("select id from casos where id in ('RBAC-A1','RBAC-B1','RBAC-L1') order by id")).map(r=>r.id),['RBAC-A1','RBAC-L1'])
assert.ok((await query('select resumo_operacao() r'))[0].r.semana)
console.log('PASS: RLS otimizada com InitPlan (zero chamada por linha em casos) mantendo isolamento de equipe.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003100_permissao_gerir_equipes.sql',repo),'utf8'))
// Supervisor recebe equipes.gerir por padrão: pode criar/editar/excluir equipes, mas segue bloqueado em cargos/RBAC
await as(supervisor)
const gestaoSup=(await query('select listar_equipes_gestao() d'))[0].d
assert.ok(gestaoSup.equipes.length>=2)
assert.ok(!('permissoes' in gestaoSup) && !('cargos' in gestaoSup))
const eqSup=(await query("select salvar_equipe(null,'Equipe Supervisor','Criada pelo supervisor',null,array[$1]::uuid[]) id",[colabB]))[0].id
await query('select excluir_equipe($1)',[eqSup])
await assert.rejects(query('select admin_listar_rbac()'),/Administrador Geral/)
await assert.rejects(query("select salvar_cargo('x','X','','todos',array[]::text[])"),/Administrador Geral/)
// Colaborador comum segue bloqueado
await as(colabA)
await assert.rejects(query('select listar_equipes_gestao()'),/gerenciar equipes/)
await assert.rejects(query("select salvar_equipe(null,'Equipe Proibida','',null,array[]::uuid[])"),/gerenciar equipes/)
console.log('PASS: permissão equipes.gerir (marcada por padrão em supervisor) libera apenas gestão de equipes mantendo cargos/RBAC exclusivos do Administrador Geral.')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003200_fix_auditoria_p0.sql',repo),'utf8'))
// 1. Sem overloads PGRST203 em chamados_da_semana e atualizar_demanda_admin
const nChamados=(await query("select count(*)::int n from pg_proc where proname='chamados_da_semana' and pronamespace='public'::regnamespace"))[0].n
const nDem=(await query("select count(*)::int n from pg_proc where proname='atualizar_demanda_admin' and pronamespace='public'::regnamespace"))[0].n
assert.equal(nChamados,1,'Esperada apenas 1 assinatura de chamados_da_semana')
assert.equal(nDem,1,'Esperada apenas 1 assinatura de atualizar_demanda_admin')
// 2. Contrato JSON completo de chamados_da_semana (com busca por autor_nome e pagina/limite)
await as(supervisor)
const chP0=(await query("select chamados_da_semana((now() at time zone 'America/Sao_Paulo')::date, null, 'retencao', null, null, 0) d"))[0].d
assert.equal(chP0.pagina,0)
assert.equal(chP0.limite,20)
assert.ok(chP0.total>=1)
const chItem=chP0.itens[0]
for (const campo of ['evento_id','aberto','responsavel_id','semana_entrada','motivo','prioridade','proximo_contato','entregador_id']) {
  assert.ok(campo in chItem, 'Campo ausente em chamados_da_semana: '+campo)
}
// 3. atualizar_demanda_admin com 2 args e com p_limpar_prazo
const demP0=(await query("select criar_demanda_admin('Auditoria P0','Nota','alta','2026-12-31',$1,'SP') id",[colabA]))[0].id
await query("select atualizar_demanda_admin($1,'em_andamento')",[demP0])
await query("select atualizar_demanda_admin(p_id := $1, p_limpar_prazo := true)",[demP0])
const demRowP0=(await query("select status,prazo from demandas_admin where id=$1",[demP0]))[0]
assert.equal(demRowP0.status,'em_andamento')
assert.equal(demRowP0.prazo,null)
await query("select excluir_demanda_admin($1)",[demP0])
// 4. painel_atendimentos filtra fila por p_autor e inclui entregador_id; meu_dia inclui entregador_id + nome_entregador
const dashP0=(await query("select painel_atendimentos('2026-11-16'::date, $1, null, null) d",[colabA]))[0].d
assert.ok(dashP0.fila.length>=1)
assert.ok(dashP0.fila.every(f=>f.responsavel_id===colabA && 'entregador_id' in f))
await as(colabA)
const diaP0=(await query("select meu_dia(0) d"))[0].d
assert.ok(diaP0.casos.length>=1)
assert.ok('entregador_id' in diaP0.casos[0] && 'nome_entregador' in diaP0.casos[0])
// 5. supervisor_le_equipe não vaza Beta para liderA (escopo equipe)
await as(liderA)
const colsLiderA=(await query('select id from colaboradores')).map(r=>r.id)
assert.ok(!colsLiderA.includes(colabB),'liderA não deve ver membro da Equipe Beta')
// 6. equipes.gerir bloqueia non-admin de vincular admin_geral ou operar com escopo equipe
await as(supervisor)
await assert.rejects(query("select definir_equipe_colaborador($1,$2)",[adminGeral,eqAlpha]),/Administrador Geral/)
await assert.rejects(query("select salvar_equipe(null,'Tentativa Admin','',null,array[$1]::uuid[])",[adminGeral]),/Administrador Geral/)
await db.exec('reset role')
await db.exec(`insert into public.cargo_permissoes(cargo_codigo,permissao_chave) values ('lider_equipe','equipes.gerir') on conflict do nothing;`)
await as(liderA)
await assert.rejects(query("select salvar_equipe(null,'Equipe Indevida','',null,array[$1]::uuid[])",[colabA]),/escopo Todos/)
// 7. reativar_colaborador bloqueia non-admin sobre admin_geral; desativar_colaborador limpa equipes.lider_id
await db.exec('reset role')
const adminGeral2='00000000-0000-4000-8000-000000000094'
await db.exec(`insert into auth.users values('${adminGeral2}'); insert into public.colaboradores(id,nome,papel) values('${adminGeral2}','Admin Dois','admin_geral');`)
await as(adminGeral)
await query('select desativar_colaborador($1, true)',[adminGeral2])
const rbacMeta=(await query('select admin_listar_rbac() d'))[0].d
const cardAdmin=rbacMeta.cargos.find(c=>c.codigo==='admin_geral')
assert.equal(cardAdmin.total_usuarios_inativos,1)
await as(supervisor)
await assert.rejects(query('select reativar_colaborador($1)',[adminGeral2]),/Administrador Geral/)
await query('select desativar_colaborador($1, false)',[liderA])
await db.exec('reset role')
assert.equal((await query("select lider_id from public.equipes where id=$1",[eqAlpha]))[0].lider_id,null)
// 8. remover_lote_do_historico funciona (colunas removida_em/lote_removido_em existem) e bloqueia escopo proprios
const loteP0=(await query('select id from public.lotes_distribuicao limit 1'))[0]?.id
assert.ok(loteP0,'Esperado ao menos 1 lote para teste de remoção')
await as(colabA)
await assert.rejects(query('select remover_lote_do_historico($1)',[loteP0]),/permissão|escopo/)
await as(supervisor)
await query('select remover_lote_do_historico($1)',[loteP0])
// 9. Desativado bloqueado nas 6 RPCs SECURITY DEFINER de novos_entregadores
await as(liderA)
await assert.rejects(query("select verificar_novo_entregador($1)",[idN1]),/aprovados/)
await assert.rejects(query("select mover_novo_entregador($1,'em_contato')",[idN1]),/aprovados/)
await assert.rejects(query("select registrar_contato_novo_entregador($1,'WhatsApp','Teste','', 'manter', null, 'em_contato', null)",[idN1]),/aprovados/)
await assert.rejects(query("select alternar_destaque_novo_entregador($1,true)",[idN1]),/aprovados/)
await assert.rejects(query("select * from evolucao_novo_entregador('new-driver-1')"),/aprovados/)
await assert.rejects(query("select * from status_producao_novos_entregadores($1::text[])",[['new-driver-1']]),/aprovados/)
console.log('PASS: auditoria P0/P1 (zero PGRST203, JSON chamados_da_semana, demandas_admin, fila por p_autor, isolamento equipe, proteção admin_geral, limpeza de líder, remoção de lote e bloqueio de inativos em novos_entregadores).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003300_ciclo_vida_casos_v1.sql',repo),'utf8'))

// 1. Sem overloads PGRST203 em resumo_semanal_insights e chamados_da_semana
const nIns=(await query("select count(*)::int n from pg_proc where proname='resumo_semanal_insights' and pronamespace='public'::regnamespace"))[0].n
const nCha=(await query("select count(*)::int n from pg_proc where proname='chamados_da_semana' and pronamespace='public'::regnamespace"))[0].n
assert.equal(nIns,1,'Esperada apenas 1 assinatura de resumo_semanal_insights')
assert.equal(nCha,1,'Esperada apenas 1 assinatura de chamados_da_semana')

const colabLife='00000000-0000-4000-8000-000000000095'
await db.exec(`insert into auth.users values('${colabLife}'); insert into public.colaboradores(id,nome,papel) values('${colabLife}','Operador Vida','colaborador');`)

const mkLinha=(semana,uuid,prio,sinal,horas='10',pedidos='12',cel='11999990001',status='')=>{
  const colunas=Array(26).fill('')
  colunas[0]=semana; colunas[1]=uuid; colunas[2]='SAO PAULO'; colunas[3]='Centro'
  colunas[4]=sinal; colunas[5]=prio; colunas[6]=horas; colunas[9]=cel; colunas[10]=pedidos
  return {semana,entregador_id:uuid,nome_entregador:'Driver '+uuid,praca:'SAO PAULO',colunas,...(status?{status_semana:status}:{})}
}

// 2. Cria base W50 e W51 fechadas + testa Monitoramento puro (1A) vs Historico insuficiente vs Em recuperacao
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W50',JSON.stringify([
  mkLinha('2026-W50','drv-mon-puro','Alta','Inatividade recente','0','0'),
  mkLinha('2026-W50','drv-mon-hist','Alta','Inatividade recente','0','0'),
  mkLinha('2026-W50','drv-mon-rec','Alta','Inatividade recente','0','0'),
  mkLinha('2026-W50','drv-reabre','Alta','Inatividade recente','0','0'),
  mkLinha('2026-W50','drv-recusa','Reativacao','Inatividade prolongada','0','0'),
  mkLinha('2026-W50','drv-tel','Reativacao','Inatividade prolongada','0','0','11911112222'),
  mkLinha('2026-W50','drv-zumbi','Reativacao','Inatividade prolongada','0','0'),
])])
// Atribui casos para colabLife testar crédito, encerramento manual, limbo, pegar_caso_aberto e log
const idsLife=(await query("select id,entregador_id from public.casos where entregador_id like 'drv-%'"))
const idByDrv=Object.fromEntries(idsLife.map(r=>[r.entregador_id,r.id]))
await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idByDrv['drv-mon-puro'],responsavel_id:null},
  {id:idByDrv['drv-reabre'],responsavel_id:null},
  {id:idByDrv['drv-recusa'],responsavel_id:null},
  {id:idByDrv['drv-tel'],responsavel_id:null},
]),colabLife,'Lote Ciclo de Vida'])
await as(colabLife)
// Registra 2 contatos com tópicos diferentes no drv-mon-puro (testa dedup de topicos e responderam único!)
await query("select registrar_contato($1,'WhatsApp','Respondeu','Baixos ganhos','manter',null,'em_contato','Pouca demanda / baixos ganhos')",[idByDrv['drv-mon-puro']])
await query("select registrar_contato($1,'WhatsApp','Respondeu','Problema na moto','manter',null,'em_contato','Problema no veículo')",[idByDrv['drv-mon-puro']])
// Fecha drv-reabre (Sem resposta), drv-recusa (Recusou -> 60d), drv-tel (Número inválido -> 30d)
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Nao atendeu','concluir',null,'encerrado',null)",[idByDrv['drv-reabre']])
await query("select registrar_contato($1,'WhatsApp','Recusou','Nao quer rodar','concluir',null,'encerrado',null)",[idByDrv['drv-recusa']])
await query("select registrar_contato($1,'WhatsApp','Número inválido','Tel errado','concluir',null,'encerrado',null)",[idByDrv['drv-tel']])
// Ao encerrar, responsavel_id vai para null (sai da carteira ativa e da RLS de ativos)
assert.equal((await query('select count(*)::int n from public.casos where id=$1',[idByDrv['drv-recusa']]))[0].n,0,'Ex-dono não vê mais caso fechado na carteira ativa')
await db.exec('reset role')
const posFecho=(await query('select responsavel_id,aberto,ultimo_desfecho,reabertura_bloqueada_ate from public.casos where id=$1',[idByDrv['drv-recusa']]))[0]
assert.equal(posFecho.responsavel_id,null)
assert.equal(posFecho.aberto,false)
assert.equal(posFecho.ultimo_desfecho,'encerrado_manual')
assert.ok(posFecho.reabertura_bloqueada_ate)
// Ex-responsável continua vendo no meu_log_de_casos e no historico_completo_entregador!
await as(colabLife)
const logEx=(await query('select meu_log_de_casos(0,null,null) d'))[0].d
assert.ok(logEx.itens.some(i=>i.id===idByDrv['drv-reabre']))
const histEx=(await query('select historico_completo_entregador($1) d',[idByDrv['drv-reabre']]))[0].d
assert.ok(histEx.eventos.some(ev=>ev.tipo==='fechado_manual'))

// 3. Semana PARCIAL (2026-W53) não cria caso, não fecha Monitoramento, não reabre
await db.exec('reset role')
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W53',JSON.stringify([
  mkLinha('2026-W53','drv-parcial-novo','Alta','Inatividade recente','0','0','11900009999','Parcial'),
  mkLinha('2026-W53','drv-mon-puro','Monitoramento','Monitoramento','15','20','11999990001','Parcial'),
  mkLinha('2026-W53','drv-reabre','Alta','Inatividade recente','0','0','11999990001','Parcial'),
])])
assert.equal((await query("select count(*)::int n from public.casos where entregador_id='drv-parcial-novo'"))[0].n,0,'Parcial não cria caso')
assert.equal((await query('select aberto from public.casos where id=$1',[idByDrv['drv-mon-puro']]))[0].aberto,true,'Parcial não fecha Monitoramento')
assert.equal((await query('select aberto from public.casos where id=$1',[idByDrv['drv-reabre']]))[0].aberto,false,'Parcial não reabre')

// 4. Semana FECHADA W51 e W52:
//    - drv-mon-puro fecha (saiu_monitoramento, responsavel_id=null)
//    - drv-mon-hist (Historico insuficiente) e drv-mon-rec (Em recuperacao) FICAM ABERTOS (1A)
//    - drv-reabre reabre no LIMBO (responsavel_id=null, atribuido_em=null) + log reaberto_risco
//    - drv-recusa permanece bloqueado (60d); drv-tel desbloqueia quando celular muda!
//    - drv-zumbi ausente em W51 e W52 é arquivado (saiu_base)!
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W51',JSON.stringify([
  mkLinha('2026-W51','drv-mon-puro','Monitoramento','Monitoramento','12','15'),
  mkLinha('2026-W51','drv-mon-hist','Monitoramento','Historico insuficiente','8','9'),
  mkLinha('2026-W51','drv-mon-rec','Monitoramento','Em recuperacao','6','7'),
  mkLinha('2026-W51','drv-reabre','Alta','Inatividade recorrente','0','0'),
  mkLinha('2026-W51','drv-recusa','Reativacao','Inatividade prolongada','0','0'),
  mkLinha('2026-W51','drv-tel','Reativacao','Inatividade prolongada','0','0','11911112222'),
])])
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W52',JSON.stringify([
  mkLinha('2026-W52','drv-mon-hist','Monitoramento','Historico insuficiente','8','9'),
  mkLinha('2026-W52','drv-mon-rec','Monitoramento','Em recuperacao','6','7'),
  mkLinha('2026-W52','drv-reabre','Alta','Inatividade recorrente','0','0'),
  mkLinha('2026-W52','drv-recusa','Reativacao','Inatividade prolongada','0','0'),
  mkLinha('2026-W52','drv-tel','Reativacao','Inatividade prolongada','0','0','11988887777'),
])])
const chk=async drv=>(await query('select aberto,etapa,responsavel_id,atribuido_em,ultimo_desfecho from public.casos where id=$1',[idByDrv[drv]]))[0]
assert.deepEqual(await chk('drv-mon-puro'),{aberto:false,etapa:'encerrado',responsavel_id:null,atribuido_em:null,ultimo_desfecho:'saiu_monitoramento'})
assert.equal((await chk('drv-mon-hist')).aberto,true,'Historico insuficiente protegido (1A)')
assert.equal((await chk('drv-mon-rec')).aberto,true,'Em recuperacao protegido (1A)')
assert.deepEqual(await chk('drv-reabre'),{aberto:true,etapa:'novo',responsavel_id:null,atribuido_em:null,ultimo_desfecho:null})
assert.equal((await chk('drv-recusa')).aberto,false,'Recusou respeita quarentena 60d (2A)')
assert.equal((await chk('drv-tel')).aberto,true,'Número inválido desbloqueia quando Celular muda (2A)')
assert.equal((await chk('drv-tel')).responsavel_id,null,'Desbloqueado volta pro limbo sem responsável')
assert.deepEqual(await chk('drv-zumbi'),{aberto:false,etapa:'encerrado',responsavel_id:null,atribuido_em:null,ultimo_desfecho:'saiu_base'})

// 5. Fix de pegar_caso_aberto: colabLife que já atendeu drv-reabre consegue puxar de volta do limbo!
await as(colabLife)
await query('select pegar_caso_aberto($1)',[idByDrv['drv-reabre']])
await db.exec('reset role')
assert.equal((await chk('drv-reabre')).responsavel_id,colabLife)
await as(colabLife)

// 6. Crédito desacoplado (3A) + dedup tópicos + responderam único + filtros p_praca/p_prioridade + fila_total
const segAtual=(await query("select date_trunc('week',(now() at time zone 'America/Sao_Paulo')::date)::date::text d"))[0].d
const insLife=(await query('select resumo_semanal_insights($1::date, null, $2, null) d',[segAtual,'SAO PAULO']))[0].d
assert.equal(insLife.resumo.responderam,1,'1 entregador único respondeu (mesmo com 2 contatos)')
const somaInfladaTopicos=insLife.topicos.reduce((s,t)=>s+Number(t.total||0),0)
assert.equal(insLife.resumo.topicos_entregadores_unicos,insLife.resumo.retencao_entregadores,'topicos_entregadores_unicos conta entregadores distintos (4)')
assert.ok(insLife.resumo.topicos_entregadores_unicos<somaInfladaTopicos,'Deduplica entregador com 2 tópicos diferentes ('+insLife.resumo.topicos_entregadores_unicos+' < '+somaInfladaTopicos+')')
const insVazio=(await query('select resumo_semanal_insights($1::date, null, $2, null) d',[segAtual,'PRACA_INEXISTENTE']))[0].d
assert.equal(insVazio.resumo.total_contatos,0,'resumo_semanal_insights respeita p_praca')
await as(supervisor)
const dashLife=(await query("select painel_atendimentos('2026-12-28'::date, null, 'SAO PAULO', null) d"))[0].d
assert.equal(dashLife.comparativo_base.semana_atual,'2026-W52','Preferência pela última semana fechada (ignora W53 parcial)')
assert.equal(dashLife.comparativo_base.parcial,false)
assert.ok('fila_total' in dashLife)
// drv-mon-puro voltou a rodar em W51 (após W50 zerado): contato antes do fim de W51 preserva crédito mesmo após sair com responsavel_id=null!
await db.exec('reset role')
await query("update public.contatos set criado_em='2026-12-16 14:00:00-03'::timestamptz where caso_id=$1",[idByDrv['drv-mon-puro']])
await as(supervisor)
const dashCred=(await query("select painel_atendimentos('2026-12-14'::date, $1, 'SAO PAULO', null) d",[colabLife]))[0].d
assert.equal(dashCred.comparativo_base.voltaram_a_rodar,1,'Crédito preservado mesmo após drv-mon-puro sair para Monitoramento com responsavel_id=null')
assert.equal(dashCred.equipe[0].voltaram_a_rodar,1,'Topo === card do colaborador')

// 7. Semana retroativa corrige motivo junto com semana_entrada/prioridade
await db.exec('reset role')
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W49',JSON.stringify([
  mkLinha('2026-W49','drv-mon-hist','Media','Queda moderada','5','6'),
])])
const retro=(await query('select semana_entrada,prioridade,motivo from public.casos where id=$1',[idByDrv['drv-mon-hist']]))[0]
assert.equal(retro.semana_entrada,'2026-W49')
assert.equal(retro.prioridade,'Media')
assert.equal(retro.motivo,'Queda moderada')

console.log('PASS: Fase 1 ciclo de vida (Monitoramento 1A, semana Parcial bloqueada, quarentena 2A + unlock celular, limbo na reabertura, zumbi saiu_base, pegar_caso_aberto, meu_log_de_casos, eventos_caso, crédito 3A desacoplado e métricas únicas).')

await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003400_inativo_longo_e_atividade_card.sql',repo),'utf8'))

const mkLinhaInat=(semana,uuid,prio,sinal,semInat,horas='0',pedidos='0')=>{
  const colunas=Array(26).fill('')
  colunas[0]=semana; colunas[1]=uuid; colunas[2]='SAO PAULO'; colunas[3]='Centro'
  colunas[4]=sinal; colunas[5]=prio; colunas[6]=horas; colunas[8]=String(semInat); colunas[10]=pedidos
  return {semana,entregador_id:uuid,nome_entregador:'Driver '+uuid,praca:'SAO PAULO',colunas}
}

// 1. Cria 4 casos W50 (4-8 sem. fica aberto; 9+ sem. com retorno/contato recente fica protegido; 9+ sem. sem proteção sai!)
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W50',JSON.stringify([
  mkLinhaInat('2026-W50','inat-novo-4a8','Reativacao','Inatividade prolongada',5),
  mkLinhaInat('2026-W50','inat-sai','Reativacao','Inatividade prolongada',8),
  mkLinhaInat('2026-W50','inat-prot-ret','Reativacao','Inatividade prolongada',8),
  mkLinhaInat('2026-W50','inat-prot-cont','Reativacao','Inatividade prolongada',8),
  mkLinhaInat('2026-W50','inat-mon-aviso','Alta','Inatividade recente',1),
])])
const idInat=Object.fromEntries((await query("select id,entregador_id from public.casos where entregador_id like 'inat-%'")).map(r=>[r.entregador_id,r.id]))

await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idInat['inat-sai'],responsavel_id:null},
  {id:idInat['inat-prot-ret'],responsavel_id:null},
  {id:idInat['inat-prot-cont'],responsavel_id:null},
  {id:idInat['inat-mon-aviso'],responsavel_id:null},
]),colabLife,'Lote 9+'])

// Supervisor abre caso não visto: atualiza ultimo_acesso_em, mas NÃO limpa visto_em do responsável!
await query('select marcar_caso_visto($1)',[idInat['inat-sai']])
await db.exec('reset role')
let rowVisto=(await query('select visto_em,ultimo_acesso_em,ultimo_acesso_por from public.casos where id=$1',[idInat['inat-sai']]))[0]
assert.equal(rowVisto.visto_em,null,'Supervisor abrir não pode marcar como visto pelo responsável')
assert.ok(rowVisto.ultimo_acesso_em && rowVisto.ultimo_acesso_por===supervisor)

// Responsável abre o caso: marca visto_em e atualiza ultimo_acesso_por
await as(colabLife)
await query('select marcar_caso_visto($1)',[idInat['inat-sai']])
await db.exec('reset role')
rowVisto=(await query('select visto_em,ultimo_acesso_em,ultimo_acesso_por from public.casos where id=$1',[idInat['inat-sai']]))[0]
assert.ok(rowVisto.visto_em && rowVisto.ultimo_acesso_por===colabLife)

// Protege inat-prot-ret (retorno futuro) e inat-prot-cont (contato recente -> trigger atualiza ultimo_contato_*)
await as(colabLife)
await query("select registrar_contato($1,'WhatsApp','Solicitou retorno','Ligar depois','agendar',(now() at time zone 'America/Sao_Paulo')::date + 5,'aguardando',null)",[idInat['inat-prot-ret']])
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Tentativa hoje','manter',null,'em_contato',null)",[idInat['inat-prot-cont']])
await db.exec('reset role')
const rowCont=(await query('select ultimo_contato_em,ultimo_contato_por,ultimo_contato_resultado from public.casos where id=$1',[idInat['inat-prot-cont']]))[0]
assert.ok(rowCont.ultimo_contato_em && rowCont.ultimo_contato_por===colabLife && rowCont.ultimo_contato_resultado==='Sem resposta')

// 2. W52 fechada:
//    - inat-chega-9 (novo com 9+ sem.) NÃO cria caso
//    - inat-sai (sem proteção) vira inativo_longo + notifica colabLife (saida_inativo)
//    - inat-prot-ret e inat-prot-cont FICAM abertos!
//    - inat-mon-aviso vira saiu_monitoramento + notifica colabLife (saida_monitoramento)
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W52',JSON.stringify([
  mkLinhaInat('2026-W52','inat-chega-9','Reativacao','Inatividade prolongada',10),
  mkLinhaInat('2026-W52','inat-novo-4a8','Reativacao','Inatividade prolongada',7),
  mkLinhaInat('2026-W52','inat-sai','Reativacao','Inatividade prolongada',10),
  mkLinhaInat('2026-W52','inat-prot-ret','Reativacao','Inatividade prolongada',10),
  mkLinhaInat('2026-W52','inat-prot-cont','Reativacao','Inatividade prolongada',10),
  mkLinhaInat('2026-W52','inat-mon-aviso','Monitoramento','Monitoramento',0,'12','14'),
])])
assert.equal((await query("select count(*)::int n from public.casos where entregador_id='inat-chega-9'"))[0].n,0,'9+ sem. novo não cria caso')
const chkInat=async drv=>(await query('select aberto,etapa,ultimo_desfecho,responsavel_id from public.casos where id=$1',[idInat[drv]]))[0]
assert.equal((await chkInat('inat-novo-4a8')).aberto,true,'4-8 sem. fica aberto em Reativacao')
assert.deepEqual(await chkInat('inat-sai'),{aberto:false,etapa:'encerrado',ultimo_desfecho:'inativo_longo',responsavel_id:null})
assert.equal((await chkInat('inat-prot-ret')).aberto,true,'Retorno futuro protege contra inativo_longo')
assert.equal((await chkInat('inat-prot-cont')).aberto,true,'Contato nos últimos 7 dias protege contra inativo_longo')
assert.deepEqual(await chkInat('inat-mon-aviso'),{aberto:false,etapa:'encerrado',ultimo_desfecho:'saiu_monitoramento',responsavel_id:null})

// Verifica avisos consolidados em public.novidades
const tiposNov=(await query("select tipo from public.novidades where destinatario_id=$1 and semana='2026-W52' order by tipo",[colabLife])).map(r=>r.tipo)
assert.ok(tiposNov.includes('saida_inativo') && tiposNov.includes('saida_monitoramento'),'Deve criar avisos consolidados de saída automática')

// 3. Verifica resumo_fila_distribuicao + saidas_automaticas no Dashboard + filtro Log inativo_longo + historico atividade
await as(supervisor)
const mix=(await query("select resumo_fila_distribuicao('SAO PAULO','livre',null,null) d"))[0].d
assert.ok(mix.total>=1 && mix.em_recuperacao>=1 && mix.historico_insuficiente>=1 && mix.reativacao>=1)
const dashSaidas=(await query("select painel_atendimentos('2026-12-21'::date, $1, 'SAO PAULO', null) d",[colabLife]))[0].d
assert.equal(dashSaidas.saidas_automaticas.inativo_longo,1)
assert.equal(dashSaidas.saidas_automaticas.saiu_monitoramento,1)
await as(colabLife)
const logInat=(await query("select meu_log_de_casos(0,null,'inativo_longo') d"))[0].d
assert.equal(logInat.itens.length,1)
assert.equal(logInat.itens[0].id,idInat['inat-sai'])
const histAtiv=(await query('select historico_completo_entregador($1) d',[idInat['inat-sai']]))[0].d
assert.ok(histAtiv.ultimo_acesso_em && histAtiv.ultimo_acesso_por_nome,'Última abertura preservada no histórico mesmo após ir para o Log')
await query('select marcar_caso_visto($1)',[idInat['inat-prot-cont']])
const histOpen=(await query('select historico_completo_entregador($1) d',[idInat['inat-prot-cont']]))[0].d
assert.ok(histOpen.visto_em && histOpen.ultimo_contato_em && histOpen.ultimo_acesso_em && histOpen.ultimo_acesso_por_nome)
const insSaidas=(await query("select resumo_semanal_insights('2026-12-21'::date, null, 'SAO PAULO', null) d"))[0].d
assert.equal(insSaidas.saidas_automaticas.inativo_longo,1)
assert.equal(insSaidas.saidas_automaticas.saiu_monitoramento,1)

console.log('PASS: Fase 1.5 (Inativo longo 9+ sem. com proteção de tratativa, avisos consolidados, mix da distribuição, saidas_automaticas nos relatórios e atividade real do card).')

// Suíte #24: Fase A+B Dashboards auditáveis (causalidade, régua material, prova nominal e filtro Equipe)
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003500_dashboards_auditaveis_v1.sql',repo),'utf8'))

// 1. Overloads únicos em pg_proc (zero PGRST203)
const overPainel=(await query("select count(*)::int n, array_agg(pronargs) args from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='painel_atendimentos'"))[0]
assert.deepEqual(overPainel,{n:1,args:[5]},'painel_atendimentos deve ter exatamente 1 overload de 5 parâmetros')
const overProva=(await query("select count(*)::int n, array_agg(pronargs) args from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='detalhe_evolucao_base'"))[0]
assert.deepEqual(overProva,{n:1,args:[7]},'detalhe_evolucao_base deve ter exatamente 1 overload de 7 parâmetros')

// 2. num_ptbr_opt e teve_producao_efetiva (>= 1.0h OU >= 1 pedido; vazio -> null)
const nums=(await query("select public.num_ptbr_opt('') a, public.num_ptbr_opt('1.234,5') b, public.num_ptbr_opt('abc') c, public.teve_producao_efetiva('0.5','0') d, public.teve_producao_efetiva('1.0','0') e, public.teve_producao_efetiva('0.2','1') f, public.teve_producao_efetiva('','') g"))[0]
assert.equal(nums.a,null)
assert.equal(Number(nums.b),1234.5)
assert.equal(nums.c,null)
assert.equal(nums.d,false)
assert.equal(nums.e,true)
assert.equal(nums.f,true)
assert.equal(nums.g,false)

// 3. Cenário isolado em CURITIBA_DASH (W51 -> W52 fechadas)
const mkDash=(semana,uuid,prio,sinal,horas,pedidos)=>{
  const colunas=Array(26).fill('')
  colunas[0]=semana; colunas[1]=uuid; colunas[2]='CURITIBA_DASH'; colunas[3]='Batel'
  colunas[4]=sinal; colunas[5]=prio; colunas[6]=horas; colunas[8]='0'; colunas[10]=pedidos
  return {semana,entregador_id:uuid,nome_entregador:'Driver '+uuid,praca:'CURITIBA_DASH',colunas}
}
// dash-mon-caiu entra em W50 como Alta para criar o caso, depois vira Monitoramento em W51 (40h/120ped) e cai em W52 (1h/2ped)
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W50',JSON.stringify([
  mkDash('2026-W50','dash-mon-caiu','Alta','Queda critica','1.0','2'),
])])
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W51',JSON.stringify([
  mkDash('2026-W51','dash-valido','Alta','Queda critica','0','0'),
  mkDash('2026-W51','dash-retro','Alta','Queda critica','0','0'),
  mkDash('2026-W51','dash-semresp','Alta','Queda critica','0','0'),
  mkDash('2026-W51','dash-ruido','Media','Queda moderada','2.0','5'),
  mkDash('2026-W51','dash-contradiz','Media','Queda moderada','1.0','15'),
  mkDash('2026-W51','dash-mon-caiu','Monitoramento','Monitoramento','40.0','120'),
  mkDash('2026-W51','dash-min-ruido','Alta','Queda critica','0','0'),
  mkDash('2026-W51','dash-vazio','Alta','Queda critica','',''),
])])
const idDash=Object.fromEntries((await query("select id,entregador_id from public.casos where entregador_id like 'dash-%'")).map(r=>[r.entregador_id,r.id]))
assert.equal(Object.keys(idDash).length,8,'Todos os 8 casos dash-* devem existir')

const eqDash=(await query("insert into public.equipes(nome,lider_id) values ('Equipe Dash',$1) returning id",[colabLife]))[0].id
await query('insert into public.equipe_membros(equipe_id,colaborador_id) values ($1,$2)',[eqDash,colabLife])

await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify(
  Object.values(idDash).map(id=>({id,responsavel_id:null}))
),colabLife,'Lote Dash'])

await as(colabLife)
for (const k of ['dash-valido','dash-retro','dash-ruido','dash-contradiz','dash-mon-caiu']) {
  await query("select registrar_contato($1,'WhatsApp','Respondeu','Contato teste','manter',null,'em_contato',null)",[idDash[k]])
}
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Nao atendeu','manter',null,'em_contato',null)",[idDash['dash-semresp']])

await db.exec('reset role')
for (const k of ['dash-valido','dash-semresp','dash-ruido','dash-contradiz','dash-mon-caiu']) {
  await query("update public.contatos set criado_em='2026-12-18 14:00:00-03'::timestamptz where caso_id=$1",[idDash[k]])
}
// Retroativo: dentro da semana avaliada (2026-W52 começa em 2026-12-21)
await query("update public.contatos set criado_em='2026-12-22 10:00:00-03'::timestamptz where caso_id=$1",[idDash['dash-retro']])

await query('select sincronizar_semana($1,$2::jsonb)',['2026-W52',JSON.stringify([
  mkDash('2026-W52','dash-valido','Media','Queda moderada','0.5','2'),
  mkDash('2026-W52','dash-retro','Media','Queda moderada','2.0','3'),
  mkDash('2026-W52','dash-semresp','Media','Queda moderada','1.5','0'),
  mkDash('2026-W52','dash-ruido','Media','Queda moderada','2.1','5'),
  mkDash('2026-W52','dash-contradiz','Media','Queda moderada','1.1','0'),
  mkDash('2026-W52','dash-mon-caiu','Monitoramento','Monitoramento','1.0','2'),
  mkDash('2026-W52','dash-min-ruido','Alta','Queda critica','0.2','0'),
  mkDash('2026-W52','dash-vazio','Media','Queda moderada','2.0','5'),
])])

await as(supervisor)
const pDash=(await query("select painel_atendimentos('2026-12-21'::date, null, 'CURITIBA_DASH', null, $1::uuid) d",[eqDash]))[0].d
assert.ok(Array.isArray(pDash.equipes) && pDash.equipes.some(e=>e.id===eqDash),'Supervisor recebe lista de equipes')
assert.equal(pDash.comparativo_base.voltaram_a_rodar,3,'Apenas dash-valido, dash-retro e dash-semresp bateram >=1.0h ou >=1 ped (ignora 0.2h e vazio)')
assert.equal(pDash.comparativo_base.voltaram_atendidos,1,'Só dash-valido teve contato engajado ANTES de W52')
assert.equal(pDash.comparativo_base.voltaram_organicos,2,'Retroativo + Sem resposta caem em orgânicos')
assert.equal(pDash.comparativo_base.elegiveis_credito,4,'4 elegíveis (valido, ruido, contradiz, mon-caiu)')
assert.equal(pDash.comparativo_base.pioraram,2,'dash-contradiz (15->0 ped) e dash-mon-caiu (Monitoramento sem blindagem) pioraram')

const cardColab=pDash.equipe.find(e=>e.id===colabLife)
assert.equal(cardColab.elegiveis_credito,4)
assert.equal(cardColab.voltaram_a_rodar,1)
assert.equal(cardColab.melhoraram,1,'Ruído +0.1h e contradição 15->0 ped NÃO contam como melhora')

// Filtro de prioridade nas saídas automáticas
const pMon=(await query("select painel_atendimentos('2026-12-21'::date, null, 'CURITIBA_DASH', 'monitoramento', null) d"))[0].d
assert.equal(pMon.saidas_automaticas.saiu_monitoramento,1)
const pAlta=(await query("select painel_atendimentos('2026-12-21'::date, null, 'CURITIBA_DASH', 'alta', null) d"))[0].d
assert.equal(pAlta.saidas_automaticas.saiu_monitoramento,0,'saidas_automaticas respeita p_prioridade')

// Prova nominal detalhe_evolucao_base bate 100% com o painel
const prVol=(await query("select detalhe_evolucao_base('2026-12-21'::date, 'voltaram', null, 'CURITIBA_DASH', null, $1::uuid, 0) d",[eqDash]))[0].d
const prVal=(await query("select detalhe_evolucao_base('2026-12-21'::date, 'voltaram_validos', null, 'CURITIBA_DASH', null, $1::uuid, 0) d",[eqDash]))[0].d
const prOrg=(await query("select detalhe_evolucao_base('2026-12-21'::date, 'voltaram_organicos', null, 'CURITIBA_DASH', null, $1::uuid, 0) d",[eqDash]))[0].d
const prPior=(await query("select detalhe_evolucao_base('2026-12-21'::date, 'pioraram', null, 'CURITIBA_DASH', null, $1::uuid, 0) d",[eqDash]))[0].d
const prMelh=(await query("select detalhe_evolucao_base('2026-12-21'::date, 'melhoraram', $2::uuid, 'CURITIBA_DASH', null, $1::uuid, 0) d",[eqDash,colabLife]))[0].d
assert.equal(prVol.total,3)
assert.equal(prVal.total,1)
assert.equal(prVal.itens[0].id,idDash['dash-valido'])
assert.equal(prOrg.total,2)
assert.equal(prPior.total,2)
assert.equal(prMelh.total,1)

// resumo_semanal_insights devolve pendencias_carteira e evolucao_pessoal
await as(colabLife)
const insDash=(await query("select resumo_semanal_insights('2026-12-21'::date, null, 'CURITIBA_DASH', null) d"))[0].d
assert.ok(insDash.pendencias_carteira && insDash.pendencias_carteira.ativos>=1)
assert.deepEqual(
  {disp:insDash.evolucao_pessoal.disponivel,eleg:insDash.evolucao_pessoal.elegiveis_credito,volt:insDash.evolucao_pessoal.voltaram_a_rodar,melh:insDash.evolucao_pessoal.melhoraram},
  {disp:true,eleg:4,volt:1,melh:1}
)

console.log('PASS: Fase A+B Dashboards auditáveis (causalidade estrita, régua material sem ruído/blindagem, prova nominal, filtro Equipe, pendências e evolução pessoal).')

// Suíte #25: Opção B — motivo real na mesma semana remove o entregador de "Sem retorno / não atendeu"
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003600_motivos_prioriza_real.sql',repo),'utf8'))

await query('select sincronizar_semana($1,$2::jsonb)',['2026-W51',JSON.stringify([
  mkDash('2026-W51','mot-misto','Alta','Queda critica','0','0'),
  mkDash('2026-W51','mot-so-sem','Alta','Queda critica','0','0'),
])])
const idMot=Object.fromEntries((await query("select id,entregador_id from public.casos where entregador_id like 'mot-%'")).map(r=>[r.entregador_id,r.id]))
await query("update public.casos set praca='RECIFE_MOT' where entregador_id like 'mot-%'")

await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idMot['mot-misto'],responsavel_id:null},
  {id:idMot['mot-so-sem'],responsavel_id:null},
]),colabLife,'Lote Motivos'])

await as(colabLife)
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Nao atendeu seg','manter',null,'em_contato',null)",[idMot['mot-misto']])
await query("select registrar_contato($1,'WhatsApp','Respondeu','Moto quebrou qua','manter',null,'em_contato','Problema no veículo')",[idMot['mot-misto']])
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Nao atendeu seg','manter',null,'em_contato',null)",[idMot['mot-so-sem']])
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Nao atendeu ter','manter',null,'em_contato',null)",[idMot['mot-so-sem']])

await db.exec('reset role')
await query("update public.contatos set criado_em='2026-12-22 10:00:00-03'::timestamptz where caso_id in ($1,$2)",[idMot['mot-misto'],idMot['mot-so-sem']])

await as(supervisor)
const insMot=(await query("select resumo_semanal_insights('2026-12-21'::date, null, 'RECIFE_MOT', null) d"))[0].d
const mapTop=Object.fromEntries(insMot.topicos.map(t=>[t.topico,t.total]))
assert.equal(insMot.resumo.topicos_entregadores_unicos,2)
assert.equal(mapTop['Problema no veículo'],1,'mot-misto permanece no motivo real')
assert.equal(mapTop['Sem retorno / não atendeu'],1,'mot-misto sai de Sem retorno; apenas mot-so-sem permanece')
assert.equal(insMot.resumo.total_contatos,4,'Contagem de tentativas não é alterada pela Opção B')
assert.equal(insMot.resultados['Sem resposta'],3,'Resultado de tentativas mantém as 3 Sem resposta')

console.log('PASS: Opção B Motivos relatados (entregador com motivo real sai de Sem retorno / não atendeu sem alterar tentativas).')

// Suíte #26: Edição auditada de contato/telefone do entregador (CelularManual protegido da sincronização + quarentena 2A)
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003700_atualizar_contato_driver.sql',repo),'utf8'))

const mkTel=(semana,uuid,cel)=>{
  const colunas=Array(26).fill('')
  colunas[0]=semana; colunas[1]=uuid; colunas[2]='FORTALEZA'; colunas[3]='IRACEMA'
  colunas[4]='Inatividade prolongada'; colunas[5]='Reativacao'; colunas[6]='0'; colunas[8]='6'; colunas[9]=cel; colunas[10]='0'
  return {semana,entregador_id:uuid,nome_entregador:'Driver '+uuid,praca:'FORTALEZA',colunas}
}
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W51',JSON.stringify([
  mkTel('2026-W51','tel-edit','85988887777'),
  mkTel('2026-W51','tel-alheio','85977776666'),
  mkTel('2026-W51','tel-quarentena','85966665555'),
])])
const idTel=Object.fromEntries((await query("select id,entregador_id from public.casos where entregador_id like 'tel-%'")).map(r=>[r.entregador_id,r.id]))

const outroColab='00000000-0000-0000-0000-000000000099'
await query("insert into auth.users(id) values ($1) on conflict do nothing",[outroColab])
await query("insert into public.colaboradores(id,nome,papel,ativo) values ($1,'Outro Tel','colaborador',true) on conflict do nothing",[outroColab])

await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idTel['tel-edit'],responsavel_id:null},
  {id:idTel['tel-quarentena'],responsavel_id:null},
]),colabLife,'Lote Tel Colab'])
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idTel['tel-alheio'],responsavel_id:null},
]),outroColab,'Lote Tel Outro'])

// Colaborador edita próprio caso e rejeita número inválido
await as(colabLife)
await assert.rejects(()=>query("select atualizar_contato_driver($1,'123')",[idTel['tel-edit']]),/DDD/i)
const resTel=(await query("select atualizar_contato_driver($1,'(85) 99999-1234') d",[idTel['tel-edit']]))[0].d
assert.equal(resTel.telefone_novo,'85999991234')
assert.equal(resTel.dados_origem.CelularManual,'85999991234')
assert.equal(resTel.dados_origem.Celular,'85988887777','Mantém o número original da base')

// Colaborador NÃO pode editar caso alheio
await assert.rejects(()=>query("select atualizar_contato_driver($1,'85911112222')",[idTel['tel-alheio']]),/permissão/i)

// Supervisor pode editar qualquer caso
await as(supervisor)
const resSup=(await query("select atualizar_contato_driver($1,'+55 85 95555-4444') d",[idTel['tel-alheio']]))[0].d
assert.equal(resSup.telefone_novo,'85955554444')

// Quarentena 2A por "Número inválido" é destravada ao alterar telefone manualmente
await as(colabLife)
await query("select registrar_contato($1,'WhatsApp','Número inválido','Tel errado','concluir',null,'encerrado',null)",[idTel['tel-quarentena']])
await db.exec('reset role')
assert.ok((await query('select reabertura_bloqueada_ate from public.casos where id=$1',[idTel['tel-quarentena']]))[0].reabertura_bloqueada_ate)
await as(supervisor)
const resUnlock=(await query("select atualizar_contato_driver($1,'85944443333') d",[idTel['tel-quarentena']]))[0].d
assert.equal(resUnlock.reabertura_bloqueada_ate,null,'Alterar telefone libera quarentena de Número inválido')

// Nova sincronização do Power BI com o telefone velho NÃO sobrescreve CelularManual
await db.exec('reset role')
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W52',JSON.stringify([
  mkTel('2026-W52','tel-edit','85988887777'),
])])
const aposSync=(await query("select dados_origem from public.casos where id=$1",[idTel['tel-edit']]))[0].dados_origem
assert.equal(aposSync.CelularManual,'85999991234','CelularManual sobrevive à importação semanal')
assert.equal((await query("select count(*)::int n from public.eventos_caso where caso_id=$1 and tipo='telefone_atualizado'",[idTel['tel-edit']]))[0].n,1)

// Restaurar para o número da base limpa CelularManual
await as(colabLife)
const resRest=(await query("select atualizar_contato_driver($1,'') d",[idTel['tel-edit']]))[0].d
assert.equal(resRest.telefone_novo,null)
assert.equal(resRest.dados_origem.CelularManual,undefined)
assert.equal(resRest.dados_origem.Celular,'85988887777')

console.log('PASS: Edição auditada de contato do driver (todos os cargos autorizados, proteção contra sobrescrita no Power BI, destravamento de quarentena 2A e restauração da base).')

// Suíte #27: Tags de canal, retorno por canal (WhatsApp/Telegram) e botão CanalPreferido no prontuário
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003800_canais_contato_e_retorno.sql',repo),'utf8'))

const overP=(await query("select count(*)::int n, array_agg(pronargs) args from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='painel_atendimentos'"))[0]
assert.deepEqual(overP,{n:1,args:[5]},'painel_atendimentos mantém assinatura única de 5 parâmetros')
const overI=(await query("select count(*)::int n, array_agg(pronargs) args from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='resumo_semanal_insights'"))[0]
assert.deepEqual(overI,{n:1,args:[4]},'resumo_semanal_insights mantém assinatura única de 4 parâmetros')

// Canal preferido: colaborador marca no próprio caso, bloqueado no alheio, sobrevive ao Power BI
await as(colabLife)
await assert.rejects(()=>query("select definir_canal_preferido($1,'SMS')",[idTel['tel-edit']]),/Canal inválido/i)
await assert.rejects(()=>query("select definir_canal_preferido($1,'WhatsApp')",[idTel['tel-alheio']]),/permissão/i)
const cPref=(await query("select definir_canal_preferido($1,'WhatsApp') d",[idTel['tel-edit']]))[0].d
assert.equal(cPref.canal_preferido,'WhatsApp')
assert.equal(cPref.dados_origem.CanalPreferido,'WhatsApp')
assert.equal((await query("select count(*)::int n from public.eventos_caso where caso_id=$1 and tipo='canal_preferido_atualizado'",[idTel['tel-edit']]))[0].n,1)

await db.exec('reset role')
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W52',JSON.stringify([
  mkTel('2026-W52','tel-edit','85988887777'),
])])
assert.equal((await query("select dados_origem->>'CanalPreferido' c from public.casos where id=$1",[idTel['tel-edit']]))[0].c,'WhatsApp','CanalPreferido sobrevive à importação')

// Retorno por canal em painel_atendimentos e resumo_semanal_insights
await query('select sincronizar_semana($1,$2::jsonb)',['2026-W51',JSON.stringify([
  mkTel('2026-W51','can-1','85911110001'),
  mkTel('2026-W51','can-2','85911110002'),
])])
const idCan=Object.fromEntries((await query("select id,entregador_id from public.casos where entregador_id like 'can-%'")).map(r=>[r.entregador_id,r.id]))
await query("update public.casos set praca='BELEM_CANAL' where entregador_id like 'can-%'")
await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idCan['can-1'],responsavel_id:null},
  {id:idCan['can-2'],responsavel_id:null},
]),colabLife,'Lote Canais'])

await as(colabLife)
await query("select registrar_contato($1,'WhatsApp','Respondeu','Ok no zap','manter',null,'em_contato',null)",[idCan['can-1']])
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Nao leu','manter',null,'em_contato',null)",[idCan['can-2']])
await query("select registrar_contato($1,'Telegram','Sem resposta','Nao respondeu tg','manter',null,'em_contato',null)",[idCan['can-1']])
await query("select registrar_contato($1,'Telegram','Solicitou retorno','Respondeu no tg','manter',null,'em_contato',null)",[idCan['can-2']])

await db.exec('reset role')
await query("update public.contatos set criado_em='2026-12-22 10:00:00-03'::timestamptz where caso_id in ($1,$2)",[idCan['can-1'],idCan['can-2']])

await as(supervisor)
const pCan=(await query("select painel_atendimentos('2026-12-21'::date, null, 'BELEM_CANAL', null, null) d"))[0].d
const mapCan=Object.fromEntries(pCan.resumo_semana.por_canal.map(c=>[c.canal,c]))
assert.deepEqual(
  {w:mapCan.WhatsApp,t:mapCan.Telegram},
  {
    w:{canal:'WhatsApp',tentativas:2,entregadores:2,retornos:1,entregadores_retorno:1},
    t:{canal:'Telegram',tentativas:2,entregadores:2,retornos:1,entregadores_retorno:1},
  }
)
await as(colabLife)
const iCan=(await query("select resumo_semanal_insights('2026-12-21'::date, null, 'BELEM_CANAL', null) d"))[0].d
assert.equal(iCan.por_canal.length,2)
assert.equal(iCan.por_canal.find(c=>c.canal==='WhatsApp').entregadores_retorno,1)
assert.equal(iCan.por_canal.find(c=>c.canal==='Telegram').entregadores_retorno,1)

console.log('PASS: Canais de contato (CanalPreferido protegido/auditado + por_canal com retornos em painel_atendimentos e resumo_semanal_insights).')

// Suíte #28: Vistoria completa de fluxos + Meu dia vivo (baixa de retorno vencido/hoje, preservação de retorno futuro, CelularManual em quarentena 2A, filtros e atendidos_hoje)
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261228003900_fluxo_atendimento_e_meu_dia.sql',repo),'utf8'))

const overM=(await query("select count(*)::int n, array_agg(pronargs) args from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='meu_dia'"))[0]
assert.deepEqual(overM,{n:1,args:[2]},'meu_dia mantém assinatura única de 2 parâmetros (p_pagina, p_filtro)')

const colabBorboleta='00000000-0000-4000-8000-000000000044'
await db.exec(`insert into auth.users values('${colabBorboleta}');insert into public.colaboradores values('${colabBorboleta}','Bia Borboleta','colaborador');`)

await query('select sincronizar_semana($1,$2::jsonb)',['2026-W52',JSON.stringify([
  mkTel('2026-W52','borb-venc','85900001111'),
  mkTel('2026-W52','borb-hoje','85900001112'),
  mkTel('2026-W52','borb-fut','85900001113'),
  mkTel('2026-W52','borb-prim','85900001114'),
])])
const idBorb=Object.fromEntries((await query("select id,entregador_id from public.casos where entregador_id like 'borb-%'")).map(r=>[r.entregador_id,r.id]))

await as(supervisor)
await query('select distribuir_lote($1::jsonb,$2::uuid,$3)',[JSON.stringify([
  {id:idBorb['borb-venc'],responsavel_id:null},
  {id:idBorb['borb-hoje'],responsavel_id:null},
  {id:idBorb['borb-fut'],responsavel_id:null},
  {id:idBorb['borb-prim'],responsavel_id:null},
]),colabBorboleta,'Lote Borboleta'])

await db.exec('reset role')
await query("update public.casos set proximo_contato=((now() at time zone 'America/Sao_Paulo')::date - 2), etapa='aguardando' where id=$1",[idBorb['borb-venc']])
await query("update public.casos set proximo_contato=((now() at time zone 'America/Sao_Paulo')::date), etapa='aguardando' where id=$1",[idBorb['borb-hoje']])
await query("update public.casos set proximo_contato=((now() at time zone 'America/Sao_Paulo')::date + 5), etapa='aguardando' where id=$1",[idBorb['borb-fut']])
const dataFuturaEsp=(await query("select proximo_contato::text d from public.casos where id=$1",[idBorb['borb-fut']]))[0].d

await as(colabBorboleta)
await query("select definir_canal_preferido($1,'Telegram')",[idBorb['borb-prim']])
await query("select atualizar_contato_driver($1,'85977776666')",[idBorb['borb-prim']])

// Chamada retrocompatível com 1 argumento + filtros por fatia
const mdTodos=(await query('select meu_dia(0) d'))[0].d
assert.equal(mdTodos.vencidos,1)
assert.equal(mdTodos.hoje,1)
assert.equal(mdTodos.primeiros,1)
assert.equal(mdTodos.total_filtrado,3)
assert.equal(mdTodos.atendidos_hoje,0)

const mdVenc=(await query("select meu_dia(0,'vencidos') d"))[0].d
assert.equal(mdVenc.total_filtrado,1)
assert.equal(mdVenc.casos[0].id,idBorb['borb-venc'])

const mdHoje=(await query("select meu_dia(0,'hoje') d"))[0].d
assert.equal(mdHoje.total_filtrado,1)
assert.equal(mdHoje.casos[0].id,idBorb['borb-hoje'])

const mdPrim=(await query("select meu_dia(0,'primeiros') d"))[0].d
assert.equal(mdPrim.total_filtrado,1)
assert.equal(mdPrim.casos[0].id,idBorb['borb-prim'])
assert.equal(mdPrim.casos[0].canal_preferido,'Telegram')

// Baixa automática de retorno vencido e de hoje com p_acao = 'manter'
await query("select registrar_contato($1,'WhatsApp','Sem resposta','Tentei contato hoje','manter',null,'em_contato',null)",[idBorb['borb-venc']])
assert.equal((await query('select proximo_contato from public.casos where id=$1',[idBorb['borb-venc']]))[0].proximo_contato,null,'Retorno vencido recebe baixa automática ao atender')

await query("select registrar_contato($1,'WhatsApp','Respondeu','Conversamos hoje','manter',null,'em_contato',null)",[idBorb['borb-hoje']])
assert.equal((await query('select proximo_contato from public.casos where id=$1',[idBorb['borb-hoje']]))[0].proximo_contato,null,'Retorno de hoje recebe baixa automática ao atender')

// Preservação de retorno futuro (> hoje) com p_acao = 'manter'
await query("select registrar_contato($1,'Telegram','Respondeu','Nota intermediária mantendo retorno futuro','manter',null,'aguardando',null)",[idBorb['borb-fut']])
assert.equal((await query('select proximo_contato::text d from public.casos where id=$1',[idBorb['borb-fut']]))[0].d,dataFuturaEsp,'Retorno futuro (> hoje) é preservado em manter')

const mdApos=(await query('select meu_dia(0) d'))[0].d
assert.equal(mdApos.vencidos,0)
assert.equal(mdApos.hoje,0)
assert.equal(mdApos.primeiros,1)
assert.equal(mdApos.atendidos_hoje,3)

// Fechamento por Número inválido registra CelularManual em celular_fechamento
await query("select registrar_contato($1,'WhatsApp','Número inválido','Número manual também inválido','concluir',null,'encerrado',null)",[idBorb['borb-prim']])
await db.exec('reset role')
const evFech=(await query("select detalhe->>'celular_fechamento' cel from public.eventos_caso where caso_id=$1 and tipo='fechado_manual'",[idBorb['borb-prim']]))[0]
assert.equal(evFech.cel,'85977776666','Quarentena 2A grava CelularManual quando existir')

console.log('PASS: Fluxo de atendimento + Meu dia vivo (baixa automática de retorno vencido/hoje, preservação de futuro, CelularManual na quarentena 2A e filtros/progresso do turno).')

// Suíte #29: Novos tópicos relatados (Pedidos fora da sub, Falta de promoções/incentivos, Rotas acima do limite de km)
await db.exec('reset role')
await db.exec(readFileSync(new URL('20261229004000_topicos_novos_auto.sql',repo),'utf8'))
assert.equal((await query("select classificar_topico('Pedidos fora da sub','Respondeu','') t"))[0].t,'Pedidos fora da sub')
assert.equal((await query("select classificar_topico(null,'Respondeu','Reclamou de pedido fora da sub toda noite') t"))[0].t,'Pedidos fora da sub')
assert.equal((await query("select classificar_topico(null,'Respondeu','Disse que está sem promoção nem incentivo') t"))[0].t,'Falta de promoções/incentivos')
assert.equal((await query("select classificar_topico(null,'Respondeu','Corridas com rota longa acima do limite de km') t"))[0].t,'Rotas acima do limite de km')
console.log('PASS: Novos tópicos relatados (explícito + detecção automática em classificar_topico).')
await db.close()
