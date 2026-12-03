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
await db.close()
