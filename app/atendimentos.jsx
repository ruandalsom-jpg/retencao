'use client'

import { useEffect, useState } from 'react'
import { PhoneCall, MessageCircle, TrendingUp, ShieldCheck, Sparkles, Clock, AlertTriangle, Users, ArrowUpRight, ArrowDownRight } from 'lucide-react'
import { hoje } from './operacao.mjs'

function segundaFeira(data) {
  if (!data) return ''
  const dia = new Date(data + 'T12:00:00Z')
  dia.setUTCDate(dia.getUTCDate() - ((dia.getUTCDay() + 6) % 7))
  return dia.toISOString().slice(0, 10)
}

function semanasDisponiveis() {
  const atual = new Date(segundaFeira(hoje()) + 'T12:00:00Z')
  return Array.from({ length: 156 }, (_, indice) => {
    const dia = new Date(atual)
    dia.setUTCDate(dia.getUTCDate() - indice * 7)
    const segunda = dia.toISOString().slice(0,10)
    dia.setUTCDate(dia.getUTCDate() + 3)
    const ano = dia.getUTCFullYear()
    const semana = Math.ceil(((dia - Date.UTC(ano,0,1,12)) / 86400000 + 1) / 7)
    return { segunda, rotulo: ano + '-W' + String(semana).padStart(2,'0') }
  })
}

const numero = valor => Number(valor || 0).toLocaleString('pt-BR', { maximumFractionDigits: 1 })
const inteiro = valor => Number(valor || 0).toLocaleString('pt-BR', { maximumFractionDigits: 0 })
const dataBR = valor => valor?.split('-').reverse().join('/') || '—'
const pct = (parte, total) => total > 0 ? Math.round((Number(parte || 0) / Number(total)) * 100) : 0
const iniciais = nome => String(nome || '?').trim().split(/\s+/).slice(0, 2).map(p => p[0]).join('').toUpperCase()

const estiloResultado = {
  'Retornou à operação': { cor: '#10b981', classe: 'res-retorno', ordem: 1 },
  'Respondeu': { cor: '#3b82f6', classe: 'res-respondeu', ordem: 2 },
  'Solicitou retorno': { cor: '#f59e0b', classe: 'res-solicitou', ordem: 3 },
  'Sem resposta': { cor: '#64748b', classe: 'res-sem', ordem: 4 },
  'Número inválido': { cor: '#f97316', classe: 'res-invalido', ordem: 5 },
  'Recusou': { cor: '#ef4444', classe: 'res-recusou', ordem: 6 },
}
const infoResultado = nome => estiloResultado[nome] || { cor: '#8b5cf6', classe: 'res-outro', ordem: 9 }

function useConsulta(db, nome, parametros, versao) {
  const chave = JSON.stringify(parametros)
  const [estado, setEstado] = useState(null)
  useEffect(() => {
    let ativo = true
    async function carregar() {
      try {
        const { data, error } = await db.rpc(nome, JSON.parse(chave))
        if (error) throw error
        if (ativo) setEstado({ chave, versao, dados: data })
      } catch (erro) {
        if (ativo) setEstado({ chave, versao, erro: erro.code === 'PGRST202'
          ? 'Ative o painel de atendimentos no Supabase para liberar esta tela.'
          : erro.message || 'Não foi possível consultar os atendimentos.' })
      }
    }
    carregar()
    return () => { ativo = false }
  }, [db, nome, chave, versao])
  return estado?.chave === chave && estado.versao === versao ? estado : null
}

function Delta({ atual, anterior, sufixo = 'vs sem. passada' }) {
  if (anterior === undefined || anterior === null) return null
  const diff = Number(atual || 0) - Number(anterior || 0)
  if (diff === 0) return <span className="kpi-delta neutro">= igual {sufixo}</span>
  const positivo = diff > 0
  return <span className={'kpi-delta ' + (positivo ? 'positivo' : 'negativo')}>
    {positivo ? <ArrowUpRight size={13} aria-hidden="true"/> : <ArrowDownRight size={13} aria-hidden="true"/>}
    {positivo ? '+' : ''}{inteiro(diff)} {sufixo}
  </span>
}

function Fila({ casos, abrir, equipe = false }) {
  return <div className="table"><table>
    <thead><tr><th>Caso / entregador</th><th>Situação</th><th>Prazo</th><th>Atraso</th><th>Praça</th>{equipe && <th>Responsável</th>}</tr></thead>
    <tbody>{casos.map(c => {
      const situacao = c.situacao || ({1:'Vencido',2:'Hoje',3:'Sem tentativa'})[c.ordem]
      const atraso = c.proximo_contato && situacao === 'Vencido'
        ? (Date.parse(hoje()) - Date.parse(c.proximo_contato)) / 86400000 : null
      const nomeDriver = c.dados_origem?.NomeDriver || c.nome_entregador
      return <tr key={c.id}><th scope="row"><button className="caso-link" onClick={() => abrir(c)}>{c.id}</button><small className="block">{nomeDriver ? nomeDriver + ' · ' + c.motivo : c.motivo}</small></th>
        <td><span className={'badge badge-'+(situacao==='Vencido'?'vencido':situacao==='Hoje'?'hoje':'')}>{situacao}</span></td>
        <td>{dataBR(c.proximo_contato)}</td><td>{atraso === null ? '—' : atraso + (atraso===1?' dia':' dias')}</td>
        <td>{c.praca}</td>{equipe && <td>{c.responsavel}</td>}
      </tr>
    })}</tbody>
  </table></div>
}

export function MeuDia({ db, versao, abrir }) {
  const [pagina, mudarPagina] = useState(0)
  const consulta = useConsulta(db, 'meu_dia', { p_pagina: pagina }, versao)
  const dados = consulta?.dados
  const total = dados ? dados.vencidos + dados.hoje + dados.primeiros : 0
  const ultimaPagina = Math.max(0, Math.ceil(total / 10) - 1)
  useEffect(() => {
    if (dados && pagina > ultimaPagina) mudarPagina(ultimaPagina)
  }, [dados, pagina, ultimaPagina])

  if (consulta?.erro) return <p className="erro" role="alert">{consulta.erro}</p>
  if (!dados) return <p role="status">Carregando sua fila…</p>
  return <section className="panel">
    <h2>Prioridades do dia</h2>
    <div className="cards">{[['Retornos vencidos',dados.vencidos],['Retornos de hoje',dados.hoje],['Primeiras tentativas',dados.primeiros]].map(([titulo,valor]) =>
      <article key={titulo}><small>{titulo}</small><strong>{numero(valor)}</strong></article>)}</div>
    {total ? <><Fila casos={dados.casos} abrir={abrir}/><div className="toolbar paginacao-central">
      <small>Página {pagina+1} de {ultimaPagina+1} · {numero(total)} casos</small>
      <button disabled={!pagina} onClick={()=>mudarPagina(pagina-1)}>Anterior</button>
      <button disabled={pagina>=ultimaPagina} onClick={()=>mudarPagina(pagina+1)}>Próxima</button>
    </div></> : <p>Nenhum retorno ou primeira tentativa pendente na sua fila.</p>}
  </section>
}

export function PainelAtendimentos({ db, versao, equipe, abrir, verCarteira, gerenciar }) {
  const [semana,setSemana] = useState(()=>segundaFeira(hoje()))
  const [autor,setAutor] = useState('')
  const [praca,setPraca] = useState('')
  const [prioridade,setPrioridade] = useState('')
  const consulta = useConsulta(db,'painel_atendimentos',{
    p_semana:semana,p_autor:autor||null,p_praca:praca.trim()||null,p_prioridade:prioridade||null,
  },versao)
  const dados = consulta?.dados
  const semanas = semanasDisponiveis()
  const rotuloSemana = semanas.find(s => s.segunda === semana)?.rotulo || semana

  // Consolidação resiliente (funciona mesmo antes de aplicar o SQL v2)
  const listaEquipe = dados?.equipe || []
  const colaboradoresVisiveis = listaEquipe.filter(p =>
    autor || p.papel !== 'supervisor' || Number(p.atendidos) > 0 || Number(p.ativos_total ?? p.ainda_atribuidos ?? 0) > 0
  ).sort((a, b) => (Number(b.atendidos || 0) - Number(a.atendidos || 0)) || (Number(b.ativos_total ?? b.ainda_atribuidos ?? 0) - Number(a.ativos_total ?? a.ainda_atribuidos ?? 0)) || a.nome.localeCompare(b.nome))

  const resumo = dados?.resumo_semana || {
    atendidos: listaEquipe.reduce((s, p) => s + Number(p.atendidos || 0), 0),
    tentativas: listaEquipe.reduce((s, p) => s + Number(p.tentativas || 0), 0),
    responderam: listaEquipe.reduce((s, p) => s + Number(p.resultados?.['Respondeu'] || 0) + Number(p.resultados?.['Solicitou retorno'] || 0) + Number(p.resultados?.['Retornou à operação'] || 0), 0),
    declararam_retorno: listaEquipe.reduce((s, p) => s + Number(p.resultados?.['Retornou à operação'] || 0), 0),
    resultados: listaEquipe.reduce((acc, p) => {
      for (const [k, v] of Object.entries(p.resultados || {})) acc[k] = (acc[k] || 0) + Number(v || 0)
      return acc
    }, {}),
  }
  const comp = dados?.comparativo_base
  const temComparativo = !!comp
  const taxaResp = pct(resumo.responderam, resumo.tentativas)
  const resultadosOrdenados = Object.entries(resumo.resultados || {})
    .filter(([, q]) => Number(q) > 0)
    .sort((a, b) => Number(b[1]) - Number(a[1]))

  return <section className="admin-dashboard">
    <section className="panel admin-filtros">
      <div className="admin-topo">
        <div>
          <h2>Acompanhamento gerencial</h2>
          <p className="admin-sub">Visão clara de quem a equipe chamou, resultados registrados e quem voltou a rodar na base.</p>
        </div>
        <span className="pill">Semana · {rotuloSemana}</span>
      </div>
      <div className="toolbar filtros-central">
        <label>Semana de atendimentos<select value={semana} onChange={e=>setSemana(e.target.value)}>
          {semanas.map(({segunda,rotulo})=><option key={segunda} value={segunda}>{rotulo}</option>)}
        </select></label>
        <label>Colaborador<select value={autor} onChange={e=>setAutor(e.target.value)}><option value="">Toda a equipe</option>{equipe.map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}</select></label>
        <label>Praça<input value={praca} onChange={e=>setPraca(e.target.value)} placeholder="Todas"/></label>
        <label>Prioridade atual<select value={prioridade} onChange={e=>setPrioridade(e.target.value)}><option value="">Todas</option><option value="alta">Alta</option><option value="media">Média</option><option value="reativacao">Reativação</option><option value="monitoramento">Monitoramento</option></select></label>
        {(autor || praca || prioridade) && <button type="button" onClick={()=>{setAutor('');setPraca('');setPrioridade('')}}>Limpar</button>}
      </div>
    </section>

    {consulta?.erro ? <p className="erro" role="alert">{consulta.erro}</p> : !dados ? <p role="status">Carregando indicadores…</p> : <>
      {/* Banner didático de resumo */}
      <div className="resumo-banner">
        <Sparkles size={18} className="resumo-banner-icone" aria-hidden="true"/>
        <p>
          Na semana <b>{rotuloSemana}</b>, {autor ? <b>{equipe.find(e=>e.id===autor)?.nome || 'o colaborador'}</b> : 'a equipe'} chamou <b>{inteiro(resumo.atendidos)} {Number(resumo.atendidos)===1?'entregador':'entregadores'}</b> ({inteiro(resumo.tentativas)} {Number(resumo.tentativas)===1?'tentativa':'tentativas'}){resumo.tentativas > 0 ? <> com <b>{taxaResp}% de retorno/resposta</b></> : null}.
          {comp?.disponivel && <> Na base do Power BI (<b>{comp.semana_atual}</b> vs <b>{comp.semana_anterior}</b>), <b>{inteiro(comp.voltaram_a_rodar)} entregadores voltaram a rodar</b> e <b>{inteiro(comp.foram_monitoramento)} saíram do risco</b> (Monitoramento).</>}
        </p>
      </div>

      {/* 4 KPI Cards principais */}
      <div className="kpis-admin">
        <article className="kpi-card kpi-azul">
          <div className="kpi-head"><small>Entregadores chamados</small><span className="kpi-icon"><PhoneCall size={16}/></span></div>
          <strong>{inteiro(resumo.atendidos)}</strong>
          <div className="kpi-meta">
            <Delta atual={resumo.atendidos} anterior={resumo.atendidos_anterior}/>
            <small>{inteiro(resumo.tentativas)} tentativas · {inteiro(resumo.declararam_retorno)} declararam retorno</small>
          </div>
        </article>

        <article className="kpi-card kpi-roxo">
          <div className="kpi-head"><small>Taxa de resposta</small><span className="kpi-icon"><MessageCircle size={16}/></span></div>
          <strong>{resumo.tentativas > 0 ? taxaResp + '%' : '—'}</strong>
          <div className="kpi-meta">
            <small>{inteiro(resumo.responderam)} de {inteiro(resumo.tentativas)} contatos responderam, agendaram ou retornaram</small>
          </div>
        </article>

        <article className="kpi-card kpi-verde">
          <div className="kpi-head"><small>Voltaram a rodar (Base)</small><span className="kpi-icon"><TrendingUp size={16}/></span></div>
          <strong>{comp?.disponivel ? inteiro(comp.voltaram_a_rodar) : '—'}</strong>
          <div className="kpi-meta">
            {comp?.disponivel
              ? <><span className="kpi-delta positivo">{comp.semana_anterior} → {comp.semana_atual}</span><small>{inteiro(comp.voltaram_atendidos)} já tinham contato da equipe</small></>
              : <small>{temComparativo ? 'Importe ao menos 2 semanas para comparar.' : 'Rode Ativar-Resumo-Administrativo.sql no Supabase.'}</small>}
          </div>
        </article>

        <article className="kpi-card kpi-ciano">
          <div className="kpi-head"><small>Saíram do risco (Monitoramento)</small><span className="kpi-icon"><ShieldCheck size={16}/></span></div>
          <strong>{comp?.disponivel ? inteiro(comp.foram_monitoramento) : '—'}</strong>
          <div className="kpi-meta">
            {comp?.disponivel
              ? <small><span className="txt-verde">▲ {inteiro(comp.melhoraram)} melhoraram</span> · <span className="txt-vermelho">▼ {inteiro(comp.pioraram)} pioraram</span></small>
              : <small>{temComparativo ? 'Aguardando 2ª semana na base.' : 'Comparativo semanal da base.'}</small>}
          </div>
        </article>
      </div>

      {/* Cards Visuais por Colaborador */}
      <section className="panel">
        <div className="admin-topo">
          <div>
            <h2><Users size={18} style={{verticalAlign:'-3px',marginRight:8}} aria-hidden="true"/>Desempenho por colaborador</h2>
            <p className="admin-sub">Quanto cada colaborador chamou na semana, os resultados obtidos e a evolução real da carteira.</p>
          </div>
        </div>
        {!colaboradoresVisiveis.length ? <p>Nenhum colaborador encontrado neste recorte.</p> :
        <div className="grid-colaboradores">
          {colaboradoresVisiveis.map(p => {
            const totalTent = Number(p.tentativas || 0)
            const resLista = Object.entries(p.resultados || {}).filter(([, q]) => Number(q) > 0)
              .sort((a, b) => infoResultado(a[0]).ordem - infoResultado(b[0]).ordem)
            const ativos = p.ativos_total ?? p.ainda_atribuidos ?? 0
            const pendentes = p.pendentes_na_carteira ?? p.sem_tentativa ?? 0
            return <article key={p.id} className="card-colaborador">
              <div className="colab-topo">
                <div className="colab-id">
                  <span className="avatar-perfil">{iniciais(p.nome)}</span>
                  <div>
                    <h3>{p.nome}</h3>
                    <small>{inteiro(ativos)} na carteira{Number(p.novos_nao_vistos) > 0 ? ' · ' + inteiro(p.novos_nao_vistos) + ' novos' : ''}</small>
                  </div>
                </div>
                <div className="colab-badges">
                  {Number(p.vencidos) > 0 && <span className="badge badge-vencido" title="Retornos vencidos"><AlertTriangle size={11} style={{verticalAlign:'-1px',marginRight:3}}/>{inteiro(p.vencidos)} venc.</span>}
                  {p.mediana_horas !== null && p.mediana_horas !== undefined && <span className="badge" title="Tempo mediano até a 1ª tentativa"><Clock size={11} style={{verticalAlign:'-1px',marginRight:3}}/>{numero(p.mediana_horas)} h</span>}
                </div>
              </div>

              <div className="colab-metricas">
                <div>
                  <small>Chamou</small>
                  <b>{inteiro(p.atendidos)}</b>
                  <span>{inteiro(totalTent)} {totalTent===1?'contato':'contatos'}</span>
                </div>
                <div>
                  <small>Voltaram</small>
                  <b className={Number(p.voltaram_a_rodar) > 0 ? 'txt-verde' : ''}>{comp?.disponivel ? inteiro(p.voltaram_a_rodar) : '—'}</b>
                  <span>{comp?.disponivel ? '▲ ' + inteiro(p.melhoraram) + ' melhor.' : 'na base'}</span>
                </div>
                <div>
                  <small>Sem 1º contato</small>
                  <b className={Number(pendentes) > 0 ? 'txt-amarelo' : ''}>{inteiro(pendentes)}</b>
                  <span>{inteiro(p.hoje)} {Number(p.hoje)===1?'retorno':'retornos'} hoje</span>
                </div>
              </div>

              <div className="colab-resultados">
                {totalTent > 0 ? <>
                  <div className="barra-empilhada" role="img" aria-label={'Resultados de ' + p.nome}>
                    {resLista.map(([nomeRes, qtd]) => <span key={nomeRes} title={nomeRes + ': ' + qtd}
                      style={{ width: (Number(qtd) / totalTent * 100) + '%', background: infoResultado(nomeRes).cor }}/>)}
                  </div>
                  <div className="chips-resultado">
                    {resLista.map(([nomeRes, qtd]) => <span key={nomeRes} className="chip-res">
                      <i style={{ background: infoResultado(nomeRes).cor }}/>{nomeRes}: <b>{inteiro(qtd)}</b>
                    </span>)}
                  </div>
                </> : <small className="sem-registro">Sem contatos registrados em {rotuloSemana}.</small>}
              </div>

              {(verCarteira || gerenciar) && <div className="colab-acoes">
                {verCarteira && <button type="button" onClick={() => verCarteira(p.id)}>Ver carteira</button>}
                {gerenciar && <button type="button" onClick={() => gerenciar(p.id)}>Gerenciar lotes</button>}
              </div>}
            </article>
          })}
        </div>}
      </section>

      {/* Painel Duplo: Resultados dos Atendimentos vs Evolução Real na Base */}
      <div className="grid-analise">
        <section className="panel">
          <h2>Resultados dos atendimentos</h2>
          <p className="admin-sub">O que a equipe registrou nos contatos de {rotuloSemana} (declarado no atendimento).</p>
          {resultadosOrdenados.length ? <div className="lista-barras">
            {resultadosOrdenados.map(([nomeRes, qtd]) => {
              const percentual = pct(qtd, resumo.tentativas)
              const info = infoResultado(nomeRes)
              return <div key={nomeRes} className="item-barra">
                <div className="item-barra-topo">
                  <span><i className="ponto-cor" style={{ background: info.cor }}/>{nomeRes}</span>
                  <b>{inteiro(qtd)} <small>({percentual}%)</small></b>
                </div>
                <div className="trilha-barra"><div style={{ width: percentual + '%', background: info.cor }}/></div>
              </div>
            })}
          </div> : <p className="sem-registro">Nenhum contato registrado na semana selecionada.</p>}
        </section>

        <section className="panel">
          <h2>Evolução real na base (Power BI)</h2>
          <p className="admin-sub">
            {comp?.disponivel
              ? <>Comparação de <b>{comp.semana_anterior}</b> para <b>{comp.semana_atual}</b> ({inteiro(comp.comparados)} entregadores com histórico nas duas semanas).</>
              : 'Comparação automática entre as duas últimas semanas importadas.'}
          </p>
          {comp?.disponivel ? <div className="lista-barras">
            {[
              ['Voltaram a rodar (0h → produziu)', comp.voltaram_a_rodar, '#10b981', inteiro(comp.voltaram_atendidos) + ' com contato registrado'],
              ['Saíram do risco (→ Monitoramento)', comp.foram_monitoramento, '#06b6d4', 'passaram para operação saudável'],
              ['Melhoraram prioridade ou horas', comp.melhoraram, '#3b82f6', 'evolução positiva na semana'],
              ['Pioraram na semana', comp.pioraram, '#ef4444', 'queda de prioridade ou produção'],
            ].map(([rotulo, valor, cor, nota]) => {
              const percentual = pct(valor, Math.max(1, comp.comparados))
              return <div key={rotulo} className="item-barra">
                <div className="item-barra-topo">
                  <span><i className="ponto-cor" style={{ background: cor }}/>{rotulo}</span>
                  <b>{inteiro(valor)} <small>({percentual}%)</small></b>
                </div>
                <div className="trilha-barra"><div style={{ width: Math.max(valor > 0 ? 3 : 0, percentual) + '%', background: cor }}/></div>
                <small className="item-barra-nota">{nota}</small>
              </div>
            })}
          </div> : <p className="sem-registro">{temComparativo ? 'Importe ao menos 2 semanas fechadas para visualizar o comparativo.' : 'Execute o SQL Ativar-Resumo-Administrativo.sql no Supabase para liberar este bloco.'}</p>}
        </section>
      </div>

      {/* Fila imediata */}
      <section className="panel">
        <h2>Casos que precisam de ação agora</h2>
        <p className="admin-sub">Até 20 casos pendentes, começando pelos retornos mais antigos. Clique para abrir o atendimento.</p>
        {dados.fila.length ? <Fila casos={dados.fila} abrir={abrir} equipe/> : <p>Nenhum caso pendente no recorte.</p>}
      </section>
    </>}
  </section>
}
