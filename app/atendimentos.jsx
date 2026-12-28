'use client'

import { useEffect, useState } from 'react'
import { PhoneCall, MessageCircle, TrendingUp, ArrowUpRight, ArrowDownRight, Tag, UserPlus, ListFilter, EyeOff, Eye, X, Copy, Check } from 'lucide-react'
import { hoje, traduzirErro } from './operacao.mjs'
import { eSemanaParcial } from './indicadores.mjs'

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

const corTopico = {
  'Pouca demanda / baixos ganhos': '#f59e0b',
  'Problema no veículo': '#ef4444',
  'Problema no app / cadastro': '#8b5cf6',
  'Indisponibilidade / saúde / pessoal': '#06b6d4',
  'Mudou de atividade / outra plataforma': '#ec4899',
  'Aguardando 1ª rota / ativação': '#10b981',
  'Sem retorno / não atendeu': '#64748b',
  'Outro': '#3b82f6',
}
const dataHoraBR = valor => valor ? new Date(valor).toLocaleString('pt-BR', { timeZone: 'America/Sao_Paulo', dateStyle: 'short', timeStyle: 'short' }) : '—'

function BlocoInsightsTopicos({ db, semana, rotuloSemana, autor, versao, modoColaborador = false, nomeUsuario = '', abrirCaso }) {
  const origem = 'retencao'
  const [topicoFiltro, setTopicoFiltro] = useState('')
  const [busca, setBusca] = useState('')
  const [pagina, setPagina] = useState(0)

  useEffect(() => {
    setPagina(0)
  }, [semana, autor, topicoFiltro, busca])

  const insightsRes = useConsulta(db, 'resumo_semanal_insights', { p_semana: semana, p_autor: autor || null }, versao)
  const chamadosRes = useConsulta(db, 'chamados_da_semana', {
    p_semana: semana,
    p_autor: autor || null,
    p_origem: origem,
    p_topico: topicoFiltro || null,
    p_busca: busca.trim() || null,
    p_pagina: pagina,
  }, versao)

  if (insightsRes?.erro) {
    if (/ainda não foi ativado|PGRST202/i.test(insightsRes.erro)) {
      return <section className="panel">
        <h2>Insights da semana por tópicos e lista de chamados</h2>
        <p className="admin-sub">Este recurso ainda não foi ativado no banco de dados. Peça ao administrador para concluir a atualização no Supabase.</p>
      </section>
    }
    return <p className="erro" role="alert">{insightsRes.erro}</p>
  }

  const dados = insightsRes?.dados
  const r = dados?.resumo
  const topicos = dados?.topicos || []
  const porColaborador = dados?.por_colaborador || []
  const lista = chamadosRes?.dados
  const totalTopicos = topicos.reduce((s, t) => s + Number(t.total || 0), 0)
  const taxaResp = r ? pct(r.responderam, r.total_contatos) : 0

  return <>
    {modoColaborador && r && <>
      <div className="resumo-banner">
        <p>
          Na semana <b>{rotuloSemana}</b>, {nomeUsuario ? <><b>{nomeUsuario}</b> atendeu</> : 'você atendeu'} <b>{inteiro(r.retencao_entregadores)} {Number(r.retencao_entregadores) === 1 ? 'entregador' : 'entregadores'}</b> ({inteiro(r.retencao_contatos)} contatos){r.total_contatos > 0 ? <> com <b>{taxaResp}% de resposta</b></> : null}.
          {topicos[0] && <> Principal tópico relatado: <b>{topicos[0].topico}</b> ({inteiro(topicos[0].retencao || topicos[0].total)} {Number(topicos[0].retencao || topicos[0].total) === 1 ? 'entregador' : 'entregadores'}).</>}
        </p>
      </div>
      <div className="kpis-admin">
        <article className="kpi-card kpi-azul">
          <div className="kpi-head"><small>Entregadores chamados</small><span className="kpi-icon"><PhoneCall size={16} strokeWidth={1.5}/></span></div>
          <strong>{inteiro(r.retencao_entregadores)}</strong>
          <div className="kpi-meta">
            <Delta atual={r.retencao_entregadores} anterior={r.retencao_anterior}/>
            <small>Retenção na semana</small>
          </div>
        </article>
        <article className="kpi-card kpi-roxo">
          <div className="kpi-head"><small>Contatos registrados</small><span className="kpi-icon"><TrendingUp size={16} strokeWidth={1.5}/></span></div>
          <strong>{inteiro(r.retencao_contatos)}</strong>
          <div className="kpi-meta">
            <small>Tentativas na semana</small>
          </div>
        </article>
        <article className="kpi-card kpi-ciano">
          <div className="kpi-head"><small>Taxa de resposta</small><span className="kpi-icon"><MessageCircle size={16} strokeWidth={1.5}/></span></div>
          <strong>{r.total_contatos > 0 ? taxaResp + '%' : '—'}</strong>
          <div className="kpi-meta">
            <small>{inteiro(r.responderam)} de {inteiro(r.total_contatos)} contatos engajaram</small>
          </div>
        </article>
      </div>
    </>}

    {/* Insights por Tópicos */}
    <section className="panel">
      <div className="admin-topo">
        <div>
          <h2><Tag size={18} style={{ verticalAlign: '-3px', marginRight: 8 }} aria-hidden="true"/>Resumo semanal por tópicos ({rotuloSemana})</h2>
          <p className="admin-sub">
            O que os entregadores relataram na semana. Clique em um tópico para filtrar a lista abaixo.
          </p>
        </div>
        {!modoColaborador && r && <span className="pill">Retenção: {inteiro(r.retencao_entregadores)} · Novos cadastros: {inteiro(r.novos_entregadores)}</span>}
      </div>

      {!dados ? <p role="status">Carregando insights por tópico…</p> :
        !topicos.length ? <p className="sem-registro">Nenhum tópico registrado ou identificado nas observações de {rotuloSemana}.</p> :
        <div className="lista-barras">
          {topicos.map(t => {
            const cor = corTopico[t.topico] || '#3b82f6'
            const percentual = pct(t.total, Math.max(1, totalTopicos))
            const ativo = topicoFiltro === t.topico
            return <div key={t.topico} className={'item-barra item-topico' + (ativo ? ' topico-ativo' : '')} onClick={() => setTopicoFiltro(ativo ? '' : t.topico)} role="button" tabIndex={0} onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setTopicoFiltro(ativo ? '' : t.topico) } }}>
              <div className="item-barra-topo">
                <span><i className="ponto-cor" style={{ background: cor }}/><b>{inteiro(t.total)} {Number(t.total) === 1 ? 'entregador relatou' : 'entregadores relataram'}</b> {t.topico}</span>
                <b>{percentual}% <small>(Ret: {inteiro(t.retencao)} · Novos: {inteiro(t.novos)})</small></b>
              </div>
              <div className="trilha-barra"><div style={{ width: Math.max(4, percentual) + '%', background: cor }}/></div>
              {t.exemplos?.length > 0 && <div className="topico-exemplos">
                {t.exemplos.map((ex, idx) => <small key={idx}>“{ex.observacao}” — <b>{ex.entregador}</b> ({ex.autor})</small>)}
              </div>}
            </div>
          })}
        </div>}
    </section>

    {/* Tópicos por colaborador (visão supervisor) */}
    {!modoColaborador && porColaborador.length > 0 && <section className="panel">
      <h2>Tópicos e atividade por colaborador ({rotuloSemana})</h2>
      <p className="admin-sub">Visão consolidada de Retenção + Novos cadastros e os principais tópicos trazidos por cada colaborador.</p>
      <div className="grid-colaboradores">
        {porColaborador.map(c => <article key={c.id} className="card-colaborador">
          <div className="colab-topo">
            <div className="colab-id">
              <span className="avatar-perfil">{iniciais(c.nome)}</span>
              <div>
                <h3>{c.nome}</h3>
                <small>{inteiro(c.total_chamados)} entregadores na semana</small>
              </div>
            </div>
          </div>
          <div className="colab-metricas">
            <div><small>Retenção</small><b>{inteiro(c.retencao_chamados)}</b><span>{inteiro(c.retencao_contatos)} contatos</span></div>
            <div><small>Novos cad.</small><b>{inteiro(c.novos_chamados)}</b><span>{inteiro(c.novos_verificados)} verif.</span></div>
            <div><small>Total</small><b>{inteiro(c.total_chamados)}</b><span>únicos</span></div>
          </div>
          <div className="chips-resultado">
            {c.topicos?.length ? c.topicos.map(tp => <span key={tp.topico} className="chip-res">
              <i style={{ background: corTopico[tp.topico] || '#3b82f6' }}/>{tp.topico}: <b>{inteiro(tp.total)}</b>
            </span>) : <small className="sem-registro">Sem tópicos classificados.</small>}
          </div>
        </article>)}
      </div>
    </section>}

    {/* Listagem paginada de quem foi chamado na semana */}
    <section className="panel">
      <div className="admin-topo">
        <div>
          <h2><ListFilter size={18} style={{ verticalAlign: '-3px', marginRight: 8 }} aria-hidden="true"/>Entregadores chamados em {rotuloSemana}</h2>
          <p className="admin-sub">Listagem organizada por semana (20 por página).</p>
        </div>
        {lista && <span className="pill">{inteiro(lista.total)} registros</span>}
      </div>
      <div className="toolbar filtros-central" style={{ marginBottom: 12 }}>
        <label>Buscar entregador ou observação<input value={busca} placeholder="Buscar" onChange={e => setBusca(e.target.value)}/></label>
        {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true"/> Tópico: {topicoFiltro}</button>}
      </div>

      {chamadosRes?.erro ? <p className="erro" role="alert">{chamadosRes.erro}</p> :
        !lista ? <p role="status">Carregando lista de chamados…</p> :
        !lista.itens.length ? <p className="sem-registro">Nenhum entregador chamado neste recorte.</p> : <>
          <div className="table"><table className="carteira-lista">
            <thead><tr><th>Entregador</th><th>Origem</th><th>Resultado / Tópico</th><th>Observação</th>{!modoColaborador && <th>Colaborador</th>}<th>Quando</th></tr></thead>
            <tbody>{lista.itens.map(item => <tr key={item.evento_id} className="caso-linha" onClick={() => {
              if (item.origem === 'retencao' && abrirCaso) {
                abrirCaso({
                  id: item.registro_id,
                  entregador_id: item.entregador_id,
                  nome_entregador: item.nome,
                  praca: item.praca,
                  etapa: item.etapa,
                  aberto: item.aberto,
                  responsavel_id: item.responsavel_id,
                  semana_entrada: item.semana_entrada,
                  motivo: item.motivo,
                  prioridade: item.prioridade,
                  proximo_contato: item.proximo_contato,
                })
              } else if (item.origem === 'novos' && irParaNovos) {
                irParaNovos()
              }
            }}>
              <th scope="row">
                <b>{item.nome}</b>
                <small className="block">{item.registro_id.slice(0, 12)}{item.praca ? ' · ' + item.praca : ''}</small>
              </th>
              <td><span className={'badge ' + (item.origem === 'novos' ? 'badge-ja-rodou' : 'badge-em-contato')}>{item.origem === 'novos' ? 'Novos cadastros' : 'Retenção'}</span></td>
              <td>
                <b>{item.resultado}</b>{item.canal ? <small> · {item.canal}</small> : null}
                {item.topico && <small className="block"><i className="ponto-cor" style={{ background: corTopico[item.topico] || '#3b82f6', marginRight: 5 }}/>{item.topico}</small>}
              </td>
              <td>{item.observacao || <small className="texto-suave">—</small>}</td>
              {!modoColaborador && <td>{item.autor_nome}</td>}
              <td>{dataHoraBR(item.criado_em)}</td>
            </tr>)}</tbody>
          </table></div>
          {lista.total > lista.limite && <div className="toolbar paginacao-central">
            <small>{inteiro(lista.total)} registros · página {pagina + 1} de {Math.max(1, Math.ceil(lista.total / lista.limite))}</small>
            <button disabled={pagina === 0} onClick={() => setPagina(pagina - 1)}>Anterior</button>
            <button disabled={(pagina + 1) * lista.limite >= lista.total} onClick={() => setPagina(pagina + 1)}>Próxima</button>
          </div>}
        </>}
    </section>
  </>
}

function DonutResultados({ resultados, total, taxaResp }) {
  const raio = 44
  const circunferencia = 2 * Math.PI * raio
  const lista = Object.entries(resultados || {})
    .filter(([, q]) => Number(q) > 0)
    .sort((a, b) => Number(b[1]) - Number(a[1]))

  let acumulado = 0
  const fatias = lista.map(([nome, qtd]) => {
    const fracao = total > 0 ? Number(qtd) / total : 0
    const comprimento = fracao * circunferencia
    const offset = -acumulado * circunferencia
    acumulado += fracao
    const cor = nome === 'Sem resposta' ? 'var(--negativo)'
      : nome === 'Retornou à operação' ? 'var(--positivo)'
      : nome === 'Respondeu' ? 'var(--destaque)'
      : nome === 'Solicitou retorno' ? 'var(--alerta)'
      : 'var(--suave)'
    return { nome, qtd: Number(qtd), comprimento, offset, cor }
  })

  return <div className="colab-donut-wrap">
    <div className="colab-donut-box">
      <svg viewBox="0 0 120 120" width="120" height="120" aria-hidden="true">
        <circle cx="60" cy="60" r={raio} fill="none" stroke="var(--elevado)" strokeWidth="12" />
        {fatias.map(f => (
          <circle
            key={f.nome}
            cx="60"
            cy="60"
            r={raio}
            fill="none"
            stroke={f.cor}
            strokeWidth="12"
            strokeDasharray={`${Math.max(0, f.comprimento - 1.5)} ${circunferencia}`}
            strokeDashoffset={f.offset}
            transform="rotate(-90 60 60)"
          />
        ))}
      </svg>
      <div className="colab-donut-centro">
        <strong>{total > 0 ? taxaResp + '%' : '—'}</strong>
        <small>resposta</small>
      </div>
    </div>
    <div className="colab-donut-legenda">
      {fatias.length ? fatias.map(f => (
        <div key={f.nome} className="colab-legenda-linha">
          <span><i className="ponto-cor" style={{ background: f.cor }} />{nomeCurtoResultado(f.nome)}</span>
          <b>{inteiro(f.qtd)} <small>({pct(f.qtd, total)}%)</small></b>
        </div>
      )) : <p className="sem-registro">Sem contatos registrados nesta semana.</p>}
    </div>
  </div>
}

export function PainelColaborador({ db, perfil, versao, abrirCaso, abrirLog }) {
  const [semana, setSemana] = useState(() => segundaFeira(hoje()))
  const [topicoFiltro, setTopicoFiltro] = useState('')
  const [busca, setBusca] = useState('')
  const [pagina, setPagina] = useState(0)
  const [copiado, setCopiado] = useState(false)

  useEffect(() => {
    setPagina(0)
  }, [semana, topicoFiltro, busca])

  const semanas = semanasDisponiveis()
  const rotuloSemana = semanas.find(s => s.segunda === semana)?.rotulo || semana

  const insightsRes = useConsulta(db, 'resumo_semanal_insights', { p_semana: semana, p_autor: null }, versao)
  const chamadosRes = useConsulta(db, 'chamados_da_semana', {
    p_semana: semana, p_autor: null, p_origem: 'retencao',
    p_topico: topicoFiltro || null, p_busca: busca.trim() || null, p_pagina: pagina,
  }, versao)

  const dados = insightsRes?.dados
  const r = dados?.resumo
  const topicos = dados?.topicos || []
  const porDia = dados?.por_dia || []
  const resultados = dados?.resultados || {}
  const lista = chamadosRes?.dados

  const totalContatos = Number(r?.retencao_contatos ?? r?.total_contatos ?? 0)
  const totalEntregadores = Number(r?.retencao_entregadores ?? r?.total_chamados ?? 0)
  const taxaResp = r ? pct(r.responderam, totalEntregadores) : 0
  const diasAtivos = porDia.filter(d => Number(d.contatos || 0) > 0).length
  const maxDia = Math.max(1, ...porDia.map(d => Number(d.contatos || 0)))
  const maxTopico = Math.max(1, ...topicos.map(t => Number(t.total || 0)))
  const totalMotivos = Number(r?.topicos_entregadores_unicos ?? totalEntregadores)

  async function copiarRelatorio() {
    if (!r) return
    const linhasRes = Object.entries(resultados)
      .filter(([, q]) => Number(q) > 0)
      .sort((a, b) => Number(b[1]) - Number(a[1]))
      .map(([k, q]) => `• ${nomeCurtoResultado(k)}: ${inteiro(q)} (${pct(q, totalContatos)}%)`)
    const linhasTop = topicos.slice(0, 5)
      .map(t => `• ${nomeCurtoTopico[t.topico] || t.topico}: ${inteiro(t.total)}`)
    const diff = totalEntregadores - Number(r.retencao_anterior || 0)
    const texto = [
      `*Resumo Semanal — ${rotuloSemana}*`,
      `Colaborador: ${perfil?.nome || '—'}`,
      ``,
      `• Entregadores chamados: *${inteiro(totalEntregadores)}* (${diff >= 0 ? '+' : ''}${inteiro(diff)} vs sem. passada)`,
      `• Contatos registrados: *${inteiro(totalContatos)}*`,
      `• Taxa de resposta: *${totalEntregadores > 0 ? taxaResp + '%' : '—'}* (${inteiro(r.responderam)} de ${inteiro(totalEntregadores)} únicos)`,
      ...(linhasRes.length ? [``, `*Resultados:*`, ...linhasRes] : []),
      ...(linhasTop.length ? [``, `*Principais motivos relatados:*`, ...linhasTop] : []),
    ].join('\n')
    try {
      await navigator.clipboard.writeText(texto)
      setCopiado(true)
      setTimeout(() => setCopiado(false), 3000)
    } catch {}
  }

  return <section className="exec-dashboard">
    <section className="panel exec-filtros">
      <div className="exec-topo">
        <div>
          <h2>Meu resumo · {perfil?.nome}</h2>
          <p className="admin-sub">Seus atendimentos, ritmo diário e motivos relatados para acompanhar e copiar no relatório semanal.</p>
        </div>
        <div className="toolbar">
          <span className="exec-semana-tag">{rotuloSemana}</span>
          <button type="button" className="primary" disabled={!r} onClick={copiarRelatorio}>
            {copiado ? <><Check size={14} strokeWidth={1.5} aria-hidden="true"/> Resumo copiado</> : <><Copy size={14} strokeWidth={1.5} aria-hidden="true"/> Copiar para relatório</>}
          </button>
        </div>
      </div>
      <div className="toolbar filtros-central">
        <label>Semana<select value={semana} onChange={e => setSemana(e.target.value)}>
          {semanas.map(({ segunda, rotulo }) => <option key={segunda} value={segunda}>{rotulo}</option>)}
        </select></label>
      </div>
    </section>

    {insightsRes?.erro ? <p className="erro" role="alert">{insightsRes.erro}</p> : !dados ? <p role="status">Carregando seu resumo semanal…</p> : <>
      {/* 4 KPIs limpos */}
      <div className="exec-kpis">
        <div className="exec-kpi">
          <small>Entregadores chamados</small>
          <strong>{inteiro(totalEntregadores)}</strong>
          <Delta atual={totalEntregadores} anterior={r.retencao_anterior} />
        </div>
        <div className="exec-kpi">
          <small>Contatos registrados</small>
          <strong>{inteiro(totalContatos)}</strong>
          <small className="texto-suave">tentativas em {rotuloSemana}</small>
        </div>
        <div className="exec-kpi">
          <small>Taxa de resposta</small>
          <strong>{totalEntregadores > 0 ? taxaResp + '%' : '—'}</strong>
          <small className="texto-suave">{inteiro(r.responderam)} de {inteiro(totalEntregadores)} únicos</small>
        </div>
        <div className="exec-kpi">
          <small>Dias ativos</small>
          <strong>{porDia.length ? `${diasAtivos}/7` : '—'}</strong>
          <small className="texto-suave">com atendimentos</small>
        </div>
      </div>

      {/* 2 Gráficos modernos lado a lado: Ritmo diário + Donut de Resultados */}
      <section className="panel exec-bloco">
        <div className="exec-duplo">
          <div>
            <h3>Ritmo diário ({rotuloSemana})</h3>
            {porDia.length ? <div className="colab-colunas-chart" role="img" aria-label={'Contatos por dia em ' + rotuloSemana}>
              {porDia.map(d => {
                const qtd = Number(d.contatos || 0)
                const altura = qtd > 0 ? Math.max(10, Math.round((qtd / maxDia) * 100)) : 0
                const pico = qtd > 0 && qtd === maxDia
                return <div key={d.dia} className="colab-col-item" title={`${d.rotulo} (${dataBR(d.dia)}): ${qtd} contatos · ${d.entregadores} entregadores`}>
                  <span className="colab-col-valor">{qtd > 0 ? inteiro(qtd) : ''}</span>
                  <div className="colab-col-trilha">
                    <div className={'colab-col-barra' + (pico ? ' pico' : '')} style={{ height: altura + '%' }} />
                  </div>
                  <span className="colab-col-rotulo">{d.rotulo}</span>
                </div>
              })}
            </div> : <p className="sem-registro">O gráfico de ritmo diário ainda não está disponível neste ambiente.</p>}
          </div>

          <div>
            <h3>Resultado dos atendimentos ({inteiro(totalContatos)})</h3>
            <DonutResultados resultados={resultados} total={totalContatos} taxaResp={taxaResp} />
          </div>
        </div>
      </section>

      {/* Saídas automáticas da semana */}
      {dados.saidas_automaticas && (Number(dados.saidas_automaticas.saiu_monitoramento)>0 || Number(dados.saidas_automaticas.inativo_longo)>0 || Number(dados.saidas_automaticas.saiu_base)>0) && (
        <section className="panel saidas-strip" aria-label="Saídas automáticas da semana">
          <small className="mix-label">Saídas automáticas da sua carteira ({rotuloSemana}):</small>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_monitoramento')}>Monitoramento (1 sem.) · <b>{inteiro(dados.saidas_automaticas.saiu_monitoramento)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('inativo_longo')}>Inativo longo (9+ sem.) · <b>{inteiro(dados.saidas_automaticas.inativo_longo)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_base')}>Saiu da base · <b>{inteiro(dados.saidas_automaticas.saiu_base)}</b></button>
        </section>
      )}

      {/* Motivos relatados */}
      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Motivos relatados ({inteiro(totalMotivos)} entregadores únicos)</h3>
          {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true"/> Limpar: {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
        </div>
        <p className="exec-nota espaco-abaixo-12">Um entregador pode citar mais de um motivo na mesma semana — as barras não somam 100%.</p>
        {topicos.length ? <div className="exec-barras exec-barras-motivos">
          {topicos.map(t => {
            const isVermelho = t.topico === 'Sem retorno / não atendeu'
            const largura = Math.max(3, Math.round((Number(t.total) / maxTopico) * 100))
            const ativo = topicoFiltro === t.topico
            return <div key={t.topico} className={'exec-barra-linha clicavel' + (ativo ? ' ativa' : '')}
              onClick={() => setTopicoFiltro(ativo ? '' : t.topico)}
              role="button" tabIndex={0} onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setTopicoFiltro(ativo ? '' : t.topico) } }}>
              <span className="exec-barra-rotulo" title={t.topico}>{nomeCurtoTopico[t.topico] || t.topico}</span>
              <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + (isVermelho ? 'vermelho' : 'azul')} style={{ width: largura + '%' }}/></div>
              <span className="exec-barra-valor exec-barra-valor-curto">{inteiro(t.total)}</span>
            </div>
          })}
        </div> : <p className="sem-registro">Nenhum motivo classificado em {rotuloSemana}.</p>}
      </section>

      {/* Lista paginada de quem chamou */}
      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Entregadores que você chamou em {rotuloSemana}</h3>
          {lista && <span className="pill">{inteiro(lista.total)} registros</span>}
        </div>
        <div className="toolbar filtros-central" style={{ marginBottom: 12 }}>
          <label>Buscar<input value={busca} placeholder="Buscar" onChange={e => setBusca(e.target.value)} /></label>
          {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true"/> {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
        </div>
        {chamadosRes?.erro ? <p className="erro" role="alert">{chamadosRes.erro}</p> :
          !lista ? <p role="status">Carregando lista…</p> :
          !lista.itens.length ? <p className="sem-registro">Nenhum entregador chamado neste recorte.</p> : <>
            <div className="table"><table className="carteira-lista">
              <thead><tr><th>Entregador</th><th>Resultado / Motivo</th><th>Observação</th><th>Quando</th></tr></thead>
              <tbody>{lista.itens.map(item => <tr key={item.evento_id} className="caso-linha" onClick={() => abrirCaso?.({
                id: item.registro_id, entregador_id: item.entregador_id, nome_entregador: item.nome,
                praca: item.praca, etapa: item.etapa, aberto: item.aberto, responsavel_id: item.responsavel_id,
                semana_entrada: item.semana_entrada, motivo: item.motivo, prioridade: item.prioridade, proximo_contato: item.proximo_contato,
              })}>
                <th scope="row"><b>{item.nome}</b><small className="block">{item.registro_id.slice(0, 12)}{item.praca ? ' · ' + item.praca : ''}</small></th>
                <td><b>{item.resultado}</b>{item.canal ? <small> · {item.canal}</small> : null}{item.topico && <small className="block">{nomeCurtoTopico[item.topico] || item.topico}</small>}</td>
                <td>{item.observacao || <small className="texto-suave">—</small>}</td>
                <td>{dataHoraBR(item.criado_em)}</td>
              </tr>)}</tbody>
            </table></div>
            {lista.total > lista.limite && <div className="toolbar paginacao-central">
              <small>{inteiro(lista.total)} registros · página {pagina + 1} de {Math.max(1, Math.ceil(lista.total / lista.limite))}</small>
              <button disabled={pagina === 0} onClick={() => setPagina(pagina - 1)}>Anterior</button>
              <button disabled={(pagina + 1) * lista.limite >= lista.total} onClick={() => setPagina(pagina + 1)}>Próxima</button>
            </div>}
          </>}
      </section>
    </>}
  </section>
}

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
        if (ativo) setEstado({ chave, versao, erro: traduzirErro(erro, 'Não foi possível consultar os atendimentos.') })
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

const nomeCurtoTopico = {
  'Pouca demanda / baixos ganhos': 'Baixos ganhos',
  'Problema no veículo': 'Veículo',
  'Problema no app / cadastro': 'App / cadastro',
  'Indisponibilidade / saúde / pessoal': 'Saúde / pessoal',
  'Mudou de atividade / outra plataforma': 'Outra plataforma',
  'Aguardando 1ª rota / ativação': '1ª rota / ativação',
  'Sem retorno / não atendeu': 'Sem retorno / não atendeu',
  'Outro': 'Outro',
}
const nomeCurtoResultado = r => r === 'Solicitou retorno' ? 'Pediu retorno' : r
const primeiroNome = nome => String(nome || '').trim().split(/\s+/)[0] || '—'
const semanaCurta = s => String(s || '').replace(/^\d{4}-/, '')

export function PainelAtendimentos({ db, versao, equipe, abrir, abrirLog, verCarteira, gerenciar, irParaNovos }) {
  const [semana, setSemana] = useState(() => segundaFeira(hoje()))
  const [autor, setAutor] = useState('')
  const [praca, setPraca] = useState('')
  const [prioridade, setPrioridade] = useState('')
  const [ocultos, setOcultos] = useState([])
  const [editandoOcultos, setEditandoOcultos] = useState(false)
  const origemLista = 'retencao'
  const [topicoFiltro, setTopicoFiltro] = useState('')
  const [buscaLista, setBuscaLista] = useState('')
  const [paginaLista, setPaginaLista] = useState(0)
  const [abrirChamados, setAbrirChamados] = useState(false)

  useEffect(() => {
    try {
      const salvo = JSON.parse(localStorage.getItem('retencao-dashboard-ocultos') || '[]')
      if (Array.isArray(salvo)) setOcultos(salvo)
    } catch {}
  }, [])

  useEffect(() => {
    setPaginaLista(0)
  }, [semana, autor, topicoFiltro, buscaLista])

  function alternarOculto(id) {
    setOcultos(atual => {
      const proximo = atual.includes(id) ? atual.filter(x => x !== id) : [...atual, id]
      try { localStorage.setItem('retencao-dashboard-ocultos', JSON.stringify(proximo)) } catch {}
      return proximo
    })
  }

  function mostrarTodos() {
    setOcultos([])
    try { localStorage.setItem('retencao-dashboard-ocultos', '[]') } catch {}
  }

  const consulta = useConsulta(db, 'painel_atendimentos', {
    p_semana: semana, p_autor: autor || null, p_praca: praca.trim() || null, p_prioridade: prioridade || null,
  }, versao)
  const insightsRes = useConsulta(db, 'resumo_semanal_insights', {
    p_semana: semana, p_autor: autor || null, p_praca: praca.trim() || null, p_prioridade: prioridade || null,
  }, versao)
  const chamadosRes = useConsulta(db, 'chamados_da_semana', {
    p_semana: semana, p_autor: autor || null, p_origem: origemLista,
    p_topico: topicoFiltro || null, p_busca: buscaLista.trim() || null, p_pagina: paginaLista,
    p_praca: praca.trim() || null, p_prioridade: prioridade || null,
  }, versao)

  const dados = consulta?.dados
  const insights = insightsRes?.dados
  const listaChamados = chamadosRes?.dados
  const semanas = semanasDisponiveis()
  const rotuloSemana = semanas.find(s => s.segunda === semana)?.rotulo || semana

  const listaEquipe = dados?.equipe || []
  const todosColaboradores = listaEquipe
    .filter(p => p.papel !== 'analista_dados' && (autor || p.papel !== 'supervisor' || Number(p.atendidos) > 0 || Number(p.ativos_total ?? p.ainda_atribuidos ?? 0) > 0))
    .sort((a, b) => (Number(b.atendidos || 0) - Number(a.atendidos || 0)) || (Number(b.ativos_total ?? b.ainda_atribuidos ?? 0) - Number(a.ativos_total ?? a.ainda_atribuidos ?? 0)) || a.nome.localeCompare(b.nome))

  const colaboradoresVisiveis = todosColaboradores.filter(p => !ocultos.includes(p.id))

  // Identifica o colaborador com melhor taxa (voltaram / chamou) entre quem chamou > 0 e teve retorno > 0
  let melhorTaxaId = null
  let melhorTaxa = 0
  for (const p of colaboradoresVisiveis) {
    const ch = Number(p.atendidos || 0)
    const volt = Number(p.voltaram_a_rodar || 0)
    if (ch > 0 && volt > 0) {
      const taxa = volt / ch
      if (taxa > melhorTaxa) { melhorTaxa = taxa; melhorTaxaId = p.id }
    }
  }

  const resumo = dados?.resumo_semana || {
    atendidos: listaEquipe.reduce((s, p) => s + Number(p.atendidos || 0), 0),
    tentativas: listaEquipe.reduce((s, p) => s + Number(p.tentativas || 0), 0),
    resultados: listaEquipe.reduce((acc, p) => {
      for (const [k, v] of Object.entries(p.resultados || {})) acc[k] = (acc[k] || 0) + Number(v || 0)
      return acc
    }, {}),
  }
  const comp = dados?.comparativo_base
  const totalTentativas = Number(resumo.tentativas || 0)
  const qtdSemResposta = Number(resumo.resultados?.['Sem resposta'] || 0)
  const pctSemResposta = pct(qtdSemResposta, totalTentativas)
  const resultadosOrdenados = Object.entries(resumo.resultados || {})
    .filter(([, q]) => Number(q) > 0)
    .sort((a, b) => Number(b[1]) - Number(a[1]))
  const maxResultado = Math.max(1, ...resultadosOrdenados.map(([, q]) => Number(q)))

  const topicos = insights?.topicos || []
  const totalMotivos = Number(insights?.resumo?.topicos_entregadores_unicos ?? insights?.resumo?.retencao_entregadores ?? 0)
  const maxMotivo = Math.max(1, ...topicos.map(t => Number(t.total || 0)))
  const novosCadastrosQtd = insights?.resumo?.novos_entregadores ?? 0

  const evolucaoLinhas = comp?.disponivel ? [
    { rotulo: 'Melhoraram', valor: Number(comp.melhoraram || 0), cor: 'azul' },
    { rotulo: 'Pioraram', valor: Number(comp.pioraram || 0), cor: 'vermelho' },
    { rotulo: 'Saíram do risco', valor: Number(comp.foram_monitoramento || 0), cor: 'azul' },
    { rotulo: 'Voltaram a rodar', valor: Number(comp.voltaram_a_rodar || 0), cor: 'azul' },
  ] : []
  const maxEvolucao = Math.max(1, ...evolucaoLinhas.map(l => l.valor))

  return <section className="exec-dashboard">
    {/* Barra superior compacta de filtros */}
    <section className="panel exec-filtros">
      <div className="exec-topo">
        <h2>Retenção de Frota{praca.trim() ? ' · ' + praca.trim() : ''}</h2>
        <div className="toolbar">
          <span className="exec-semana-tag">{rotuloSemana}</span>
          <button type="button" className="btn-ocultar-colab" aria-expanded={editandoOcultos} onClick={() => setEditandoOcultos(v => !v)}>
            <EyeOff size={14} strokeWidth={1.5} aria-hidden="true"/> Ocultar colaboradores{ocultos.length > 0 ? ' (' + ocultos.length + ')' : ''}
          </button>
        </div>
      </div>

      <div className="toolbar filtros-central">
        <label>Semana<select value={semana} onChange={e => setSemana(e.target.value)}>
          {semanas.map(({ segunda, rotulo }) => <option key={segunda} value={segunda}>{rotulo}</option>)}
        </select></label>
        <label>Colaborador<select value={autor} onChange={e => setAutor(e.target.value)}>
          <option value="">Toda a equipe</option>
          {equipe.map(p => <option key={p.id} value={p.id}>{p.nome}</option>)}
        </select></label>
        <label>Praça<input value={praca} onChange={e => setPraca(e.target.value)} placeholder="Todas"/></label>
        <label>Prioridade<select value={prioridade} onChange={e => setPrioridade(e.target.value)}>
          <option value="">Todas</option><option value="alta">Alta</option><option value="media">Média</option><option value="reativacao">Reativação</option><option value="monitoramento">Monitoramento</option>
        </select></label>
        {(autor || praca || prioridade) && <button type="button" onClick={() => { setAutor(''); setPraca(''); setPrioridade('') }}>Limpar</button>}
      </div>

      {editandoOcultos && <div className="exec-ocultos-box">
        <div className="exec-ocultos-topo">
          <small>Marque quem deseja <b>ocultar</b> nos cards de colaboradores abaixo:</small>
          {ocultos.length > 0 && <button type="button" onClick={mostrarTodos}><Eye size={13} aria-hidden="true"/> Mostrar todos</button>}
        </div>
        <div className="exec-ocultos-lista">
          {todosColaboradores.map(p => {
            const estaOculto = ocultos.includes(p.id)
            return <label key={p.id} className={'exec-oculto-chip' + (estaOculto ? ' oculto' : '')}>
              <input type="checkbox" checked={estaOculto} onChange={() => alternarOculto(p.id)}/>
              <span>{p.nome}</span>
            </label>
          })}
        </div>
      </div>}
    </section>

    {consulta?.erro ? <p className="erro" role="alert">{consulta.erro}</p> : !dados ? <p role="status">Carregando indicadores…</p> : <>
      {/* 1) 4 KPIs enxutos no topo */}
      <div className="exec-kpis">
        <div className="exec-kpi">
          <small>Entregadores únicos</small>
          <strong>{inteiro(resumo.atendidos)}</strong>
        </div>
        <div className="exec-kpi">
          <small>Tentativas de contato</small>
          <strong>{inteiro(totalTentativas)}</strong>
        </div>
        <div className="exec-kpi">
          <small>Sem resposta (tentativas)</small>
          <strong className="exec-num-vermelho">{totalTentativas > 0 ? pctSemResposta + '%' : '—'}</strong>
        </div>
        <div className="exec-kpi">
          <small>Voltaram a rodar{comp?.parcial ? ' (Parcial)' : ''}</small>
          <strong>{comp?.disponivel ? inteiro(comp.voltaram_a_rodar) : '—'}</strong>
        </div>
      </div>

      {/* 2) Painel duplo de barras limpas: Resultado dos atendimentos | Evolução da base */}
      <section className="panel exec-bloco">
        <div className="exec-duplo">
          <div>
            <h3>Resultado dos atendimentos ({inteiro(totalTentativas)})</h3>
            {resultadosOrdenados.length ? <div className="exec-barras">
              {resultadosOrdenados.map(([nomeRes, qtd]) => {
                const isVermelho = nomeRes === 'Sem resposta'
                const largura = Math.max(3, Math.round((Number(qtd) / maxResultado) * 100))
                return <div key={nomeRes} className="exec-barra-linha">
                  <span className="exec-barra-rotulo">{nomeCurtoResultado(nomeRes)}</span>
                  <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + (isVermelho ? 'vermelho' : 'azul')} style={{ width: largura + '%' }}/></div>
                  <span className="exec-barra-valor">{inteiro(qtd)} · {pct(qtd, totalTentativas)}%</span>
                </div>
              })}
            </div> : <p className="sem-registro">Nenhum contato registrado em {rotuloSemana}.</p>}
          </div>

          <div>
            <h3>
              {comp?.disponivel
                ? `Evolução da base ${semanaCurta(comp.semana_anterior)} → ${semanaCurta(comp.semana_atual)}${eSemanaParcial(comp.semana_atual) ? ' (Parcial)' : ''} (${inteiro(comp.comparados)})`
                : 'Evolução da base (Power BI)'}
            </h3>
            {comp?.disponivel ? <>
              <div className="exec-barras">
                {evolucaoLinhas.map(l => {
                  const largura = Math.max(l.valor > 0 ? 3 : 0, Math.round((l.valor / maxEvolucao) * 100))
                  return <div key={l.rotulo} className="exec-barra-linha">
                    <span className="exec-barra-rotulo">{l.rotulo}</span>
                    <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + l.cor} style={{ width: largura + '%' }}/></div>
                    <span className="exec-barra-valor">{inteiro(l.valor)} · {pct(l.valor, Math.max(1, comp.comparados))}%</span>
                  </div>
                })}
              </div>
              <p className="exec-nota">
                Base comparada: {inteiro(comp.comparados)} entregadores únicos. Dos {inteiro(comp.voltaram_a_rodar)} que voltaram (&ge; 60s online ou &ge; 1 pedido), {inteiro(comp.voltaram_atendidos)} tinham contato nos 45 dias anteriores. Indicadores independentes — não somam 100%.
              </p>
            </> : <p className="sem-registro">Importe ao menos 2 semanas fechadas para visualizar a evolução da base.</p>}
          </div>
        </div>
      </section>

      {/* Saídas automáticas da semana (análise separada da carteira ativa) */}
      {dados.saidas_automaticas && (Number(dados.saidas_automaticas.saiu_monitoramento)>0 || Number(dados.saidas_automaticas.inativo_longo)>0 || Number(dados.saidas_automaticas.saiu_base)>0) && (
        <section className="panel saidas-strip" aria-label="Saídas automáticas da semana">
          <small className="mix-label">Saídas automáticas ({rotuloSemana}):</small>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_monitoramento')}>Monitoramento (1 sem.) · <b>{inteiro(dados.saidas_automaticas.saiu_monitoramento)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('inativo_longo')}>Inativo longo (9+ sem.) · <b>{inteiro(dados.saidas_automaticas.inativo_longo)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_base')}>Saiu da base · <b>{inteiro(dados.saidas_automaticas.saiu_base)}</b></button>
          {Number(dados.saidas_automaticas.da_equipe)>0 && <small className="texto-suave">({inteiro(dados.saidas_automaticas.da_equipe)} saíram da mesa da equipe)</small>}
        </section>
      )}

      {/* 3) Motivos relatados (barras horizontais limpas, clicáveis) */}
      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Motivos relatados ({inteiro(totalMotivos)} entregadores únicos)</h3>
          {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true"/> Limpar: {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
        </div>
        <p className="exec-nota espaco-abaixo-12">Um entregador pode citar mais de um motivo na mesma semana.</p>
        {topicos.length ? <div className="exec-barras exec-barras-motivos">
          {topicos.map(t => {
            const isVermelho = t.topico === 'Sem retorno / não atendeu'
            const largura = Math.max(3, Math.round((Number(t.total) / maxMotivo) * 100))
            const ativo = topicoFiltro === t.topico
            return <div key={t.topico} className={'exec-barra-linha clicavel' + (ativo ? ' ativa' : '')}
              onClick={() => { setTopicoFiltro(ativo ? '' : t.topico); if (!ativo) setAbrirChamados(true) }}
              role="button" tabIndex={0} onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setTopicoFiltro(ativo ? '' : t.topico); if (!ativo) setAbrirChamados(true) } }}>
              <span className="exec-barra-rotulo" title={t.topico}>{nomeCurtoTopico[t.topico] || t.topico}</span>
              <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + (isVermelho ? 'vermelho' : 'azul')} style={{ width: largura + '%' }}/></div>
              <span className="exec-barra-valor exec-barra-valor-curto">{inteiro(t.total)}</span>
            </div>
          })}
        </div> : <p className="sem-registro">Nenhum motivo classificado em {rotuloSemana}.</p>}
      </section>

      {/* 4) Por colaborador (faixa enxuta de cards com carteira ativa, destaque na melhor taxa e opção de ocultar) */}
      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Por colaborador</h3>
          <div className="toolbar">
            <span className="pill">Carteira ativa: {inteiro(colaboradoresVisiveis.reduce((s, p) => s + Number(p.ativos_total ?? p.ainda_atribuidos ?? 0), 0))} casos</span>
            {ocultos.length > 0 && <button type="button" onClick={mostrarTodos}><Eye size={13} aria-hidden="true"/> Mostrar {ocultos.length} oculto(s)</button>}
          </div>
        </div>
        {!colaboradoresVisiveis.length ? <p className="sem-registro">Nenhum colaborador visível neste recorte.</p> :
          <div className="exec-colab-grid">
            {colaboradoresVisiveis.map(p => {
              const ehMelhor = comp?.disponivel && p.id === melhorTaxaId
              const selecionado = autor === p.id
              const ativos = Number(p.ativos_total ?? p.ainda_atribuidos ?? 0)
              return <div key={p.id} className={'exec-colab-card' + (ehMelhor ? ' destaque-taxa' : '') + (selecionado ? ' selecionado' : '')}>
                <button type="button" className="exec-colab-card-btn"
                  aria-pressed={selecionado}
                  onClick={() => setAutor(selecionado ? '' : p.id)}
                  title={p.nome + ' — ' + inteiro(ativos) + ' casos na carteira · clique para filtrar'}>
                  <b>{primeiroNome(p.nome)}</b>
                  <small>{inteiro(ativos)} na carteira · chamou {inteiro(p.atendidos)}</small>
                  <strong>{comp?.disponivel ? inteiro(p.voltaram_a_rodar) : '—'}</strong>
                  <span className="exec-colab-sub">{ehMelhor ? 'voltaram · melhor taxa' : 'voltaram'}</span>
                </button>
                <button type="button" className="exec-colab-hide" aria-label={'Ocultar ' + p.nome} title={'Ocultar ' + p.nome}
                  onClick={() => alternarOculto(p.id)}>
                  <EyeOff size={14} strokeWidth={1.5} aria-hidden="true"/>
                </button>
              </div>
            })}
          </div>}
        {autor && (verCarteira || gerenciar) && <div className="toolbar" style={{ marginTop: 12 }}>
          {verCarteira && <button type="button" onClick={() => verCarteira(autor)}>Ver carteira de {primeiroNome(equipe.find(e => e.id === autor)?.nome)}</button>}
          {gerenciar && <button type="button" onClick={() => gerenciar(autor)}>Gerenciar lotes</button>}
        </div>}
      </section>

      {/* 5) Detalhamentos recolhíveis (mantém o dashboard limpo sem perder profundidade) */}
      <details className="panel detalhes-admin" open={abrirChamados} onToggle={e => setAbrirChamados(e.currentTarget.open)}>
        <summary>Ver entregadores chamados em {rotuloSemana} ({listaChamados ? inteiro(listaChamados.total) : '…'})</summary>
        <div className="detalhes-admin-corpo">
          <div className="toolbar filtros-central">
            <label>Buscar<input value={buscaLista} placeholder="Buscar" onChange={e => setBuscaLista(e.target.value)}/></label>
            {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true"/> {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
          </div>
          {!listaChamados ? <p role="status">Carregando chamados…</p> :
            !listaChamados.itens.length ? <p className="sem-registro">Nenhum registro neste recorte.</p> : <>
              <div className="table"><table className="carteira-lista">
                <thead><tr><th>Entregador</th><th>Origem</th><th>Resultado / Motivo</th><th>Observação</th><th>Colaborador</th><th>Quando</th></tr></thead>
                <tbody>{listaChamados.itens.map(item => <tr key={item.evento_id} className="caso-linha" onClick={() => {
                  if (item.origem === 'retencao' && abrir) {
                    abrir({
                      id: item.registro_id, entregador_id: item.entregador_id, nome_entregador: item.nome,
                      praca: item.praca, etapa: item.etapa, aberto: item.aberto, responsavel_id: item.responsavel_id,
                      semana_entrada: item.semana_entrada, motivo: item.motivo, prioridade: item.prioridade, proximo_contato: item.proximo_contato,
                    })
                  } else if (item.origem === 'novos' && irParaNovos) irParaNovos()
                }}>
                  <th scope="row"><b>{item.nome}</b><small className="block">{item.registro_id.slice(0, 12)}{item.praca ? ' · ' + item.praca : ''}</small></th>
                  <td><span className={'badge ' + (item.origem === 'novos' ? 'badge-ja-rodou' : 'badge-em-contato')}>{item.origem === 'novos' ? 'Novos' : 'Retenção'}</span></td>
                  <td><b>{item.resultado}</b>{item.topico && <small className="block">{nomeCurtoTopico[item.topico] || item.topico}</small>}</td>
                  <td>{item.observacao || <small className="texto-suave">—</small>}</td>
                  <td>{item.autor_nome}</td>
                  <td>{dataHoraBR(item.criado_em)}</td>
                </tr>)}</tbody>
              </table></div>
              {listaChamados.total > listaChamados.limite && <div className="toolbar paginacao-central">
                <small>{inteiro(listaChamados.total)} registros · página {paginaLista + 1} de {Math.max(1, Math.ceil(listaChamados.total / listaChamados.limite))}</small>
                <button disabled={paginaLista === 0} onClick={() => setPaginaLista(paginaLista - 1)}>Anterior</button>
                <button disabled={(paginaLista + 1) * listaChamados.limite >= listaChamados.total} onClick={() => setPaginaLista(paginaLista + 1)}>Próxima</button>
              </div>}
            </>}
        </div>
      </details>

      <details className="panel detalhes-admin">
        <summary>Ver casos que precisam de ação agora ({dados.fila_total > (dados.fila?.length || 0) ? `mostrando ${inteiro(dados.fila?.length || 0)} de ${inteiro(dados.fila_total)}` : inteiro(dados.fila_total ?? dados.fila?.length ?? 0)})</summary>
        <div className="detalhes-admin-corpo">
          {dados.fila?.length ? <Fila casos={dados.fila} abrir={abrir} equipe/> : <p>Nenhum caso pendente no recorte.</p>}
        </div>
      </details>
    </>}
  </section>
}
