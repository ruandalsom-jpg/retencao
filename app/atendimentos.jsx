'use client'

import { useEffect, useState } from 'react'
import { ArrowUpRight, ArrowDownRight, EyeOff, Eye, X, Copy, Check, Play, CheckCircle2, AlertCircle, Calendar, Sparkles } from 'lucide-react'
import { hoje, traduzirErro } from './operacao.mjs'

function segundaFeira(data) {
  if (!data) return ''
  const dia = new Date(data + 'T12:00:00Z')
  dia.setUTCDate(dia.getUTCDate() - ((dia.getUTCDay() + 6) % 7))
  return dia.toISOString().slice(0, 10)
}

function rotuloSemanaIso(segundaStr) {
  const dia = new Date(segundaStr + 'T12:00:00Z')
  dia.setUTCDate(dia.getUTCDate() + 3)
  const ano = dia.getUTCFullYear()
  const semana = Math.ceil(((dia - Date.UTC(ano, 0, 1, 12)) / 86400000 + 1) / 7)
  return ano + '-W' + String(semana).padStart(2, '0')
}

function periodoSemanaBR(segundaStr) {
  if (!segundaStr) return ''
  const ini = new Date(segundaStr + 'T12:00:00Z')
  const fim = new Date(ini)
  fim.setUTCDate(fim.getUTCDate() + 6)
  const fmt = d => String(d.getUTCDate()).padStart(2, '0') + '/' + String(d.getUTCMonth() + 1).padStart(2, '0')
  return `${fmt(ini)} a ${fmt(fim)}`
}

function diaAntesSemanaBR(iso) {
  const m = /^(\d{4})-W(\d{2})$/.exec(String(iso || ''))
  if (!m) return ''
  const jan4 = new Date(Date.UTC(Number(m[1]), 0, 4, 12))
  const seg1 = new Date(jan4)
  seg1.setUTCDate(jan4.getUTCDate() - ((jan4.getUTCDay() + 6) % 7))
  seg1.setUTCDate(seg1.getUTCDate() + (Number(m[2]) - 1) * 7 - 1)
  return String(seg1.getUTCDate()).padStart(2, '0') + '/' + String(seg1.getUTCMonth() + 1).padStart(2, '0')
}

function semanasDisponiveis() {
  const atual = new Date(segundaFeira(hoje()) + 'T12:00:00Z')
  return Array.from({ length: 156 }, (_, indice) => {
    const dia = new Date(atual)
    dia.setUTCDate(dia.getUTCDate() - indice * 7)
    const segunda = dia.toISOString().slice(0, 10)
    return { segunda, rotulo: rotuloSemanaIso(segunda) }
  })
}

const numero = valor => Number(valor || 0).toLocaleString('pt-BR', { maximumFractionDigits: 1 })
const inteiro = valor => Number(valor || 0).toLocaleString('pt-BR', { maximumFractionDigits: 0 })
const dataBR = valor => valor?.split('-').reverse().join('/') || '—'
const pct = (parte, total) => total > 0 ? Math.round((Number(parte || 0) / Number(total)) * 100) : 0
const pctExibicao = (parte, total) => {
  if (!(total > 0)) return '0%'
  const val = (Number(parte || 0) / Number(total)) * 100
  if (val > 0 && val < 1) return val.toLocaleString('pt-BR', { minimumFractionDigits: 1, maximumFractionDigits: 1 }) + '%'
  return Math.round(val) + '%'
}
const dataHoraBR = valor => valor ? new Date(valor).toLocaleString('pt-BR', { timeZone: 'America/Sao_Paulo', dateStyle: 'short', timeStyle: 'short' }) : '—'

const rotuloTipoEvolucao = {
  melhoraram: 'Melhoraram',
  pioraram: 'Pioraram',
  saidos_risco: 'Saíram do risco',
  voltaram: 'Voltaram (base)',
  voltaram_validos: 'Voltaram · contato válido',
  voltaram_organicos: 'Voltaram (orgânicos)',
}

const nomeCurtoTopico = {
  'Pouca demanda / baixos ganhos': 'Baixos ganhos',
  'Pedidos fora da sub': 'Fora da sub',
  'Falta de promoções/incentivos': 'Sem promoções',
  'Rotas acima do limite de km': 'Rotas acima do km',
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
const formatarPrio = p => ({ Reativacao: 'Reativação', Media: 'Média' }[p] || p || '—')
const classeCanal = canal => {
  const c = String(canal || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').trim().toLowerCase()
  if (c === 'whatsapp') return 'badge-canal-whatsapp'
  if (c === 'telegram') return 'badge-canal-telegram'
  if (c === 'ligacao') return 'badge-canal-ligacao'
  return 'badge-canal-outro'
}

function BlocoCanais({ canais }) {
  if (!canais?.length) return null
  return <div className="exec-canais-grid">
    {canais.map(ch => {
      const taxa = pct(ch.entregadores_retorno, ch.entregadores)
      return <article key={ch.canal} className="exec-canal-card">
        <div className="exec-canal-topo">
          <span className={'badge ' + classeCanal(ch.canal)}>{ch.canal}</span>
          <strong className="exec-canal-taxa">{ch.entregadores > 0 ? taxa + '%' : '—'}</strong>
        </div>
        <small>{inteiro(ch.entregadores_retorno)} de {inteiro(ch.entregadores)} entregadores c/ retorno</small>
        <small>{inteiro(ch.retornos)} de {inteiro(ch.tentativas)} tentativas c/ retorno</small>
      </article>
    })}
  </div>
}

function useConsulta(db, nome, parametros, versao) {
  const ativoReq = parametros !== null
  const chave = ativoReq ? JSON.stringify(parametros) : ''
  const [estado, setEstado] = useState(null)
  useEffect(() => {
    if (!ativoReq) return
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
  }, [db, nome, chave, versao, ativoReq])
  return ativoReq && estado?.chave === chave && estado.versao === versao ? estado : null
}

function Delta({ atual, anterior, sufixo = 'vs sem. passada' }) {
  if (anterior === undefined || anterior === null) return null
  const diff = Number(atual || 0) - Number(anterior || 0)
  if (diff === 0) return <span className="kpi-delta neutro">= igual {sufixo}</span>
  const positivo = diff > 0
  return <span className={'kpi-delta ' + (positivo ? 'positivo' : 'negativo')}>
    {positivo ? <ArrowUpRight size={13} strokeWidth={1.5} aria-hidden="true" /> : <ArrowDownRight size={13} strokeWidth={1.5} aria-hidden="true" />}
    {positivo ? '+' : ''}{inteiro(diff)} {sufixo}
  </span>
}

function DonutResultados({ resultados, total, tentativasResp }) {
  const raio = 44
  const circunferencia = 2 * Math.PI * raio
  const lista = Object.entries(resultados || {})
    .filter(([, q]) => Number(q) > 0)
    .sort((a, b) => Number(b[1]) - Number(a[1]))

  const respTent = tentativasResp !== undefined && tentativasResp !== null
    ? Number(tentativasResp)
    : ['Respondeu', 'Solicitou retorno', 'Retornou à operação']
      .reduce((s, k) => s + Number(resultados?.[k] || 0), 0)
  const taxaTentativas = pct(respTent, total)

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
        <strong>{total > 0 ? taxaTentativas + '%' : '—'}</strong>
        <small>das tentativas</small>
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

function TabelaProvaEvolucao({ consulta, pagina, mudarPagina, abrirCaso }) {
  if (consulta?.erro) return <p className="erro" role="alert">{consulta.erro}</p>
  const dados = consulta?.dados
  if (!dados) return <p role="status">Carregando prova nominal…</p>
  if (!dados.itens?.length) return <p className="sem-registro">Nenhum entregador encontrado neste recorte de evolução.</p>

  return <>
    <div className="table"><table className="carteira-lista">
      <thead><tr><th scope="col">Entregador</th><th scope="col">Faixa</th><th scope="col">Produção</th><th scope="col">Contato válido (45d antes)</th></tr></thead>
      <tbody>{dados.itens.map(item => <tr key={item.id} className="caso-linha" onClick={() => abrirCaso?.(item)}>
        <th scope="row">
          <b>{item.nome_entregador}</b>
          <small className="block">{item.id.slice(0, 12)}{item.praca ? ' · ' + item.praca : ''}</small>
        </th>
        <td>{formatarPrio(item.prio_ant)} → <b>{formatarPrio(item.prio_at)}</b></td>
        <td>
          <span>{numero(item.ped_ant)} → <b>{numero(item.ped_at)}</b> ped</span>
          <small className="block">{numero(item.sh_ant)} → {numero(item.sh_at)}h online</small>
        </td>
        <td>
          {item.contato_autor_id ? <>
            <b>{nomeCurtoResultado(item.contato_resultado)}</b> · {primeiroNome(item.contato_autor_nome)}
            <small className="block">
              {dataHoraBR(item.contato_data)}
              {Number(item.outros_autores_qtd || 0) > 0 ? ` · +${inteiro(item.outros_autores_qtd)} outro${Number(item.outros_autores_qtd) === 1 ? '' : 's'}` : ''}
            </small>
          </> : <small className="texto-suave">Sem contato válido na janela</small>}
        </td>
      </tr>)}</tbody>
    </table></div>
    {dados.total > dados.limite && <div className="toolbar paginacao-central">
      <small>{inteiro(dados.total)} registros · página {pagina + 1} de {Math.max(1, Math.ceil(dados.total / dados.limite))}</small>
      <button type="button" disabled={pagina === 0} onClick={() => mudarPagina(pagina - 1)}>Anterior</button>
      <button type="button" disabled={(pagina + 1) * dados.limite >= dados.total} onClick={() => mudarPagina(pagina + 1)}>Próxima</button>
    </div>}
  </>
}

function Fila({ casos, abrir, equipe = false }) {
  return <div className="table"><table className="carteira-lista fila-prioridade-tabela">
    <thead><tr><th scope="col">Entregador / Caso</th><th scope="col">Prioridade</th><th scope="col">Situação</th><th scope="col">Prazo</th><th scope="col">Atraso</th><th scope="col">Praça</th>{equipe && <th scope="col">Responsável</th>}<th scope="col">Ação</th></tr></thead>
    <tbody>{casos.map(c => {
      const situacao = c.situacao || ({ 1: 'Vencido', 2: 'Hoje', 3: 'Sem tentativa' })[c.ordem]
      const atraso = c.proximo_contato && situacao === 'Vencido'
        ? Math.round((Date.parse(hoje()) - Date.parse(c.proximo_contato)) / 86400000) : null
      const nomeDriver = c.dados_origem?.NomeDriver || c.nome_entregador
      const prio = formatarPrio(c.prioridade_atual || c.prioridade)
      const prioSlug = String(c.prioridade_atual || c.prioridade || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').trim().toLowerCase()
      return <tr key={c.id} className={'caso-linha' + (situacao === 'Vencido' ? ' tendencia-linha-piora' : situacao === 'Hoje' ? ' tendencia-linha-destaque' : '')} onClick={() => abrir(c, casos)}>
        <th scope="row">
          <button type="button" className="caso-link" onClick={e => { e.stopPropagation(); abrir(c, casos) }}>
            {nomeDriver || c.id.slice(0, 12)}
          </button>
          <small className="block">{nomeDriver ? c.id.slice(0, 12) + ' · ' : ''}{c.motivo}</small>
        </th>
        <td>
          <span className={'badge badge-' + prioSlug}>{prio}</span>
          {c.canal_preferido && <> <span className={'badge ' + classeCanal(c.canal_preferido)}>{c.canal_preferido}</span></>}
        </td>
        <td><span className={'badge badge-' + (situacao === 'Vencido' ? 'vencido' : situacao === 'Hoje' ? 'hoje' : 'novo')}>{situacao}</span></td>
        <td>{dataBR(c.proximo_contato)}</td>
        <td>{atraso === null ? '—' : <span className="alerta-atraso">{atraso} {atraso === 1 ? 'dia' : 'dias'}</span>}</td>
        <td>{c.praca}</td>
        {equipe && <td>{c.responsavel}</td>}
        <td><button type="button" className="btn-atender-fila" onClick={e => { e.stopPropagation(); abrir(c, casos) }}>Atender →</button></td>
      </tr>
    })}</tbody>
  </table></div>
}

export function MeuDia({ db, versao, abrir }) {
  const [pagina, mudarPagina] = useState(0)
  const [filtroDia, setFiltroDia] = useState('')
  const [suportaFiltro, setSuportaFiltro] = useState(true)
  const consulta = useConsulta(
    db,
    'meu_dia',
    suportaFiltro ? { p_pagina: pagina, p_filtro: filtroDia || null } : { p_pagina: pagina },
    versao
  )

  useEffect(() => {
    if (suportaFiltro && consulta?.erro && /ainda não foi ativado|PGRST202/i.test(consulta.erro)) {
      setSuportaFiltro(false)
    }
  }, [suportaFiltro, consulta?.erro])

  const dados = consulta?.dados
  const totalGeral = dados ? Number(dados.vencidos || 0) + Number(dados.hoje || 0) + Number(dados.primeiros || 0) : 0
  const totalFiltrado = dados
    ? (dados.total_filtrado !== undefined
      ? Number(dados.total_filtrado)
      : filtroDia === 'vencidos' ? Number(dados.vencidos || 0)
      : filtroDia === 'hoje' ? Number(dados.hoje || 0)
      : filtroDia === 'primeiros' ? Number(dados.primeiros || 0)
      : totalGeral)
    : 0
  const atendidosHoje = Number(dados?.atendidos_hoje || 0)
  const metaTurno = atendidosHoje + totalGeral
  const progressoPct = metaTurno > 0 ? Math.round((atendidosHoje / metaTurno) * 100) : 100
  const ultimaPagina = Math.max(0, Math.ceil(totalFiltrado / 10) - 1)

  useEffect(() => {
    if (dados && pagina > ultimaPagina) mudarPagina(ultimaPagina)
  }, [dados, pagina, ultimaPagina])

  if (consulta?.erro && !(suportaFiltro && /ainda não foi ativado|PGRST202/i.test(consulta.erro))) {
    return <p className="erro" role="alert">{consulta.erro}</p>
  }
  if (!dados) return <p role="status">Carregando sua fila…</p>

  const cartoes = [
    { chave: 'vencidos', titulo: 'Retornos vencidos', sub: 'Prioridade máxima', valor: dados.vencidos, tom: 'rubi', Icone: AlertCircle },
    { chave: 'hoje', titulo: 'Retornos de hoje', sub: 'Combinados p/ hoje', valor: dados.hoje, tom: 'ambar', Icone: Calendar },
    { chave: 'primeiros', titulo: 'Primeiras tentativas', sub: 'Ainda sem contato', valor: dados.primeiros, tom: 'esmeralda', Icone: Sparkles },
  ]

  const casosVisiveis = (!suportaFiltro && filtroDia)
    ? (dados.casos || []).filter(c => (filtroDia === 'vencidos' && c.ordem === 1) || (filtroDia === 'hoje' && c.ordem === 2) || (filtroDia === 'primeiros' && c.ordem === 3))
    : (dados.casos || [])

  return <section className="meudia-cockpit">
    <section className="panel meudia-hero">
      <div className="meudia-hero-topo">
        <div>
          <span className="meudia-kicker">Ritual diário de retenção</span>
          <h2>Prioridades do seu turno</h2>
          <p className="admin-sub">Clique em uma faixa abaixo para focar ou inicie o atendimento contínuo com avanço automático.</p>
        </div>
        <div className="toolbar">
          {filtroDia && <button type="button" onClick={() => { setFiltroDia(''); mudarPagina(0) }}><X size={14} strokeWidth={1.5} aria-hidden="true" /> Ver toda a fila ({inteiro(totalGeral)})</button>}
          {casosVisiveis.length > 0 && (
            <button type="button" className="primary meudia-btn-iniciar" onClick={() => abrir(casosVisiveis[0], casosVisiveis)}>
              <Play size={14} strokeWidth={1.75} fill="currentColor" aria-hidden="true" /> Iniciar fila ({inteiro(casosVisiveis.length)})
            </button>
          )}
        </div>
      </div>

      {dados.atendidos_hoje !== undefined && (
        <div className="meudia-progresso" aria-label="Progresso do dia">
          <div className="meudia-progresso-meta">
            <span><b>{inteiro(atendidosHoje)}</b> {atendidosHoje === 1 ? 'entregador atendido hoje' : 'entregadores atendidos hoje'}</span>
            <span><b>{inteiro(totalGeral)}</b> pendentes · {progressoPct}% do turno concluído</span>
          </div>
          <div className="meudia-progresso-trilha">
            <div className="meudia-progresso-fill" style={{ width: Math.max(atendidosHoje > 0 ? 4 : 0, progressoPct) + '%' }} />
          </div>
        </div>
      )}

      <div className="meudia-cards">
        {cartoes.map(({ chave, titulo, sub, valor, tom, Icone }) => {
          const ativo = filtroDia === chave
          return <button
            key={chave}
            type="button"
            aria-pressed={ativo}
            className={`meudia-card tom-${tom}${ativo ? ' ativo' : ''}`}
            onClick={() => { setFiltroDia(ativo ? '' : chave); mudarPagina(0) }}
          >
            <div className="meudia-card-head">
              <span>{titulo}</span>
              <Icone size={16} strokeWidth={1.5} aria-hidden="true" />
            </div>
            <strong>{inteiro(valor)}</strong>
            <small>{ativo ? 'Filtro ativo · clique p/ limpar' : sub}</small>
          </button>
        })}
      </div>
    </section>

    <section className="panel">
      {totalGeral === 0 ? (
        <div className="meudia-zerado">
          <CheckCircle2 size={28} strokeWidth={1.5} aria-hidden="true" />
          <div>
            <h3>Fila prioritária em dia</h3>
            <p>Nenhum retorno vencido, agendado para hoje ou primeira tentativa pendente. Você pode avançar acompanhamentos em Carteira.</p>
          </div>
        </div>
      ) : casosVisiveis.length === 0 ? (
        <p className="sem-registro">Nenhum caso pendente nesta faixa. <button type="button" className="caso-link" onClick={() => { setFiltroDia(''); mudarPagina(0) }}>Ver todas as prioridades</button></p>
      ) : <>
        <Fila casos={casosVisiveis} abrir={abrir} />
        <div className="toolbar paginacao-central">
          <small>Página {pagina + 1} de {ultimaPagina + 1} · {inteiro(totalFiltrado)} {totalFiltrado === 1 ? 'caso' : 'casos'}</small>
          <button type="button" disabled={!pagina} onClick={() => mudarPagina(pagina - 1)}>Anterior</button>
          <button type="button" disabled={pagina >= ultimaPagina} onClick={() => mudarPagina(pagina + 1)}>Próxima</button>
        </div>
      </>}
    </section>
  </section>
}

export function PainelColaborador({ db, perfil, versao, abrirCaso, abrirLog }) {
  const [semana, setSemana] = useState(() => segundaFeira(hoje()))
  const [topicoFiltro, setTopicoFiltro] = useState('')
  const [busca, setBusca] = useState('')
  const [pagina, setPagina] = useState(0)
  const [copiado, setCopiado] = useState(false)
  const [abrirChamadosColab, setAbrirChamadosColab] = useState(false)
  const [abrirProva, setAbrirProva] = useState(false)
  const [tipoEvolucao, setTipoEvolucao] = useState('voltaram_validos')
  const [paginaEvolucao, setPaginaEvolucao] = useState(0)

  useEffect(() => {
    setPagina(0)
  }, [semana, topicoFiltro, busca])

  useEffect(() => {
    setPaginaEvolucao(0)
  }, [semana, tipoEvolucao])

  const semanas = semanasDisponiveis()
  const rotuloSemana = semanas.find(s => s.segunda === semana)?.rotulo || semana

  const insightsRes = useConsulta(db, 'resumo_semanal_insights', { p_semana: semana, p_autor: null }, versao)
  const chamadosRes = useConsulta(db, 'chamados_da_semana', abrirChamadosColab ? {
    p_semana: semana, p_autor: null, p_origem: 'retencao',
    p_topico: topicoFiltro || null, p_busca: busca.trim() || null, p_pagina: pagina,
  } : null, versao)
  const provaRes = useConsulta(db, 'detalhe_evolucao_base', abrirProva ? {
    p_semana: semana, p_tipo: tipoEvolucao, p_autor: null,
    p_praca: null, p_prioridade: null, p_equipe_id: null, p_pagina: paginaEvolucao,
  } : null, versao)

  const dados = insightsRes?.dados
  const r = dados?.resumo
  const pend = dados?.pendencias_carteira
  const ev = dados?.evolucao_pessoal
  const topicos = dados?.topicos || []
  const porDia = dados?.por_dia || []
  const resultados = dados?.resultados || {}
  const porCanal = dados?.por_canal || []
  const lista = chamadosRes?.dados

  const totalContatos = Number(r?.retencao_contatos ?? r?.total_contatos ?? 0)
  const totalEntregadores = Number(r?.retencao_entregadores ?? r?.total_chamados ?? 0)
  const taxaResp = r ? pct(r.responderam, totalEntregadores) : 0
  const tentativasResp = r?.tentativas_responderam
  const diasAtivos = porDia.filter(d => Number(d.contatos || 0) > 0).length
  const maxDia = Math.max(1, ...porDia.map(d => Number(d.contatos || 0)))
  const maxTopico = Math.max(1, ...topicos.map(t => Number(t.total || 0)))
  const totalMotivos = Number(r?.topicos_entregadores_unicos ?? totalEntregadores)

  function abrirTipoProva(tipo) {
    if (abrirProva && tipoEvolucao === tipo) {
      setAbrirProva(false)
      return
    }
    setTipoEvolucao(tipo)
    setPaginaEvolucao(0)
    setAbrirProva(true)
  }

  async function copiarRelatorio() {
    if (!r) return
    const linhasRes = Object.entries(resultados)
      .filter(([, q]) => Number(q) > 0)
      .sort((a, b) => Number(b[1]) - Number(a[1]))
      .map(([k, q]) => `• ${nomeCurtoResultado(k)}: ${inteiro(q)} (${pct(q, totalContatos)}% das tentativas)`)
    const linhasCanal = porCanal.map(ch => `• ${ch.canal}: ${inteiro(ch.entregadores_retorno)} de ${inteiro(ch.entregadores)} entregadores c/ retorno (${pct(ch.entregadores_retorno, ch.entregadores)}%) · ${inteiro(ch.retornos)}/${inteiro(ch.tentativas)} tentativas`)
    const linhasTop = topicos.slice(0, 5)
      .map(t => `• ${nomeCurtoTopico[t.topico] || t.topico}: ${inteiro(t.total)}`)
    const diff = totalEntregadores - Number(r.retencao_anterior || 0)
    const texto = [
      `*Resumo Semanal — ${rotuloSemana}*`,
      `Colaborador: ${perfil?.nome || '—'}`,
      ``,
      `*Entregadores (únicos):*`,
      `• Chamados na semana: *${inteiro(totalEntregadores)}* (${diff >= 0 ? '+' : ''}${inteiro(diff)} vs sem. passada)`,
      `• Taxa de resposta: *${totalEntregadores > 0 ? taxaResp + '%' : '—'}* (${inteiro(r.responderam)} de ${inteiro(totalEntregadores)} únicos)`,
      ...(ev?.disponivel ? [
        `• Voltaram c/ contato válido (${semanaCurta(ev.semana_anterior)} → ${semanaCurta(ev.semana_atual)}): *${inteiro(ev.voltaram_a_rodar)}* de ${inteiro(ev.elegiveis_credito)} elegíveis (45d)`,
        `• Melhoraram c/ contato válido: *${inteiro(ev.melhoraram)}*`,
      ] : []),
      ...(linhasRes.length ? [``, `*Resultados (${inteiro(totalContatos)} tentativas):*`, ...linhasRes] : []),
      ...(linhasCanal.length ? [``, `*Retorno por canal:*`, ...linhasCanal] : []),
      ...(linhasTop.length ? [``, `*Principais motivos relatados (únicos):*`, ...linhasTop] : []),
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
          <p className="admin-sub">Seus atendimentos, pendências, evolução causal e motivos relatados para acompanhar e copiar no relatório semanal.</p>
        </div>
        <div className="toolbar">
          <span className="exec-semana-tag">{rotuloSemana} · {periodoSemanaBR(semana)}</span>
          <button type="button" className="primary" disabled={!r} onClick={copiarRelatorio}>
            {copiado ? <><Check size={14} strokeWidth={1.5} aria-hidden="true" /> Resumo copiado</> : <><Copy size={14} strokeWidth={1.5} aria-hidden="true" /> Copiar para relatório</>}
          </button>
        </div>
      </div>
      <div className="toolbar filtros-central">
        <label>Semana<select value={semana} onChange={e => setSemana(e.target.value)}>
          {semanas.map(({ segunda, rotulo }) => <option key={segunda} value={segunda}>{rotulo} ({periodoSemanaBR(segunda)})</option>)}
        </select></label>
      </div>
    </section>

    {insightsRes?.erro ? <p className="erro" role="alert">{insightsRes.erro}</p> : !dados ? <p role="status">Carregando seu resumo semanal…</p> : <>
      <section className="panel exec-contexto" aria-label="Contexto das semanas">
        <span><b>Atendimentos:</b> {periodoSemanaBR(semana)} <small>(ações registradas na semana · inclui follow-up de semanas anteriores)</small></span>
        {ev?.disponivel && <span><b>Retorno fechado:</b> {semanaCurta(ev.semana_anterior)} → {semanaCurta(ev.semana_atual)} <small>(contatos até {diaAntesSemanaBR(ev.semana_atual)})</small></span>}
      </section>
      <div className="exec-kpis">
        <div className="exec-kpi">
          <small>Entregadores chamados</small>
          <strong>{inteiro(totalEntregadores)}</strong>
          <div className="exec-kpi-rodape"><Delta atual={totalEntregadores} anterior={r.retencao_anterior} /></div>
        </div>
        <div className="exec-kpi">
          <small>Contatos registrados</small>
          <strong>{inteiro(totalContatos)}</strong>
          <div className="exec-kpi-rodape"><small className="exec-kpi-sub">tentativas em {rotuloSemana}</small></div>
        </div>
        <div className="exec-kpi">
          <small>Taxa de resposta</small>
          <strong>{totalEntregadores > 0 ? taxaResp + '%' : '—'}</strong>
          <div className="exec-kpi-rodape"><small className="exec-kpi-sub">{inteiro(r.responderam)} de {inteiro(totalEntregadores)} únicos</small></div>
        </div>
        <div className="exec-kpi">
          <small>Dias ativos</small>
          <strong>{porDia.length ? `${diasAtivos}/7` : '—'}</strong>
          <div className="exec-kpi-rodape"><small className="exec-kpi-sub">com atendimentos</small></div>
        </div>
      </div>

      {pend && (
        <section className="panel exec-strip" aria-label="Pendências da sua carteira">
          <small className="mix-label">Sua carteira agora:</small>
          <span className="exec-strip-chip">Ativos <b>{inteiro(pend.ativos)}</b></span>
          <span className="exec-strip-chip">Não vistos <b>{inteiro(pend.nao_vistos)}</b></span>
          <span className="exec-strip-chip">Vencidos <b>{inteiro(pend.vencidos)}</b></span>
          <span className="exec-strip-chip">Hoje <b>{inteiro(pend.hoje)}</b></span>
          <span className="exec-strip-chip">Sem tentativa <b>{inteiro(pend.sem_tentativa)}</b></span>
        </section>
      )}

      {ev?.disponivel && (
        <section className="panel exec-strip" aria-label="Sua evolução causal">
          <small className="mix-label">Retorno fechado ({semanaCurta(ev.semana_anterior)} → {semanaCurta(ev.semana_atual)} · até {diaAntesSemanaBR(ev.semana_atual)}):</small>
          <button type="button" aria-pressed={abrirProva && tipoEvolucao === 'voltaram_validos'} className={'exec-strip-chip clicavel' + (abrirProva && tipoEvolucao === 'voltaram_validos' ? ' ativo' : '')} onClick={() => abrirTipoProva('voltaram_validos')}>
            Voltaram c/ contato válido <b>{inteiro(ev.voltaram_a_rodar)}</b>
          </button>
          <button type="button" aria-pressed={abrirProva && tipoEvolucao === 'melhoraram'} className={'exec-strip-chip clicavel' + (abrirProva && tipoEvolucao === 'melhoraram' ? ' ativo' : '')} onClick={() => abrirTipoProva('melhoraram')}>
            Melhoraram <b>{inteiro(ev.melhoraram)}</b>
          </button>
          <span className="exec-strip-chip">Elegíveis 45d <b>{inteiro(ev.elegiveis_credito)}</b></span>
        </section>
      )}

      {ev?.disponivel && (
        <details className="panel detalhes-admin" open={abrirProva} onToggle={e => setAbrirProva(e.currentTarget.open)}>
          <summary>Ver prova da sua evolução · {semanaCurta(ev.semana_anterior)} → {semanaCurta(ev.semana_atual)} · até {diaAntesSemanaBR(ev.semana_atual)} ({rotuloTipoEvolucao[tipoEvolucao] || 'Voltaram · contato válido'})</summary>
          <div className="detalhes-admin-corpo">
            <div className="toolbar visualizacao exec-prova-abas">
              {['voltaram_validos', 'melhoraram'].map(t => (
                <button key={t} type="button" aria-pressed={tipoEvolucao === t} onClick={() => { setTipoEvolucao(t); setPaginaEvolucao(0) }}>
                  {rotuloTipoEvolucao[t]}
                </button>
              ))}
            </div>
            <TabelaProvaEvolucao consulta={provaRes} pagina={paginaEvolucao} mudarPagina={setPaginaEvolucao} abrirCaso={abrirCaso} />
          </div>
        </details>
      )}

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
            <DonutResultados resultados={resultados} total={totalContatos} tentativasResp={tentativasResp} />
          </div>
        </div>
      </section>

      {porCanal.length > 0 && (
        <section className="panel exec-bloco">
          <h3>Retorno por canal ({rotuloSemana})</h3>
          <BlocoCanais canais={porCanal} />
        </section>
      )}

      {dados.saidas_automaticas && (Number(dados.saidas_automaticas.saiu_monitoramento) > 0 || Number(dados.saidas_automaticas.inativo_longo) > 0 || Number(dados.saidas_automaticas.saiu_base) > 0) && (
        <section className="panel saidas-strip" aria-label="Saídas automáticas da semana">
          <small className="mix-label">Saídas automáticas da sua carteira ({rotuloSemana}):</small>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_monitoramento')}>Monitoramento (1 sem.) · <b>{inteiro(dados.saidas_automaticas.saiu_monitoramento)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('inativo_longo')}>Inativo longo (9+ sem.) · <b>{inteiro(dados.saidas_automaticas.inativo_longo)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_base')}>Saiu da base · <b>{inteiro(dados.saidas_automaticas.saiu_base)}</b></button>
        </section>
      )}

      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Motivos relatados ({inteiro(totalMotivos)} entregadores únicos)</h3>
          {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true" /> Limpar: {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
        </div>
        <p className="exec-nota espaco-abaixo-12">Quem informou motivo real na semana sai de Sem retorno / não atendeu (ainda pode aparecer em mais de um motivo real). Clique para ver os chamados.</p>
        {topicos.length ? <div className="exec-barras exec-barras-motivos">
          {topicos.map(t => {
            const isVermelho = t.topico === 'Sem retorno / não atendeu'
            const largura = Math.max(3, Math.round((Number(t.total) / maxTopico) * 100))
            const ativo = topicoFiltro === t.topico
            return <div key={t.topico} className={'exec-barra-linha clicavel' + (ativo ? ' ativa' : '')}
              onClick={() => { setTopicoFiltro(ativo ? '' : t.topico); if (!ativo) setAbrirChamadosColab(true) }}
              role="button" tabIndex={0} onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setTopicoFiltro(ativo ? '' : t.topico); if (!ativo) setAbrirChamadosColab(true) } }}>
              <span className="exec-barra-rotulo" title={t.topico}>{nomeCurtoTopico[t.topico] || t.topico}</span>
              <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + (isVermelho ? 'vermelho' : 'azul')} style={{ width: largura + '%' }} /></div>
              <span className="exec-barra-valor exec-barra-valor-curto">{inteiro(t.total)}</span>
            </div>
          })}
        </div> : <p className="sem-registro">Nenhum motivo classificado em {rotuloSemana}.</p>}
      </section>

      <details className="panel detalhes-admin" open={abrirChamadosColab} onToggle={e => setAbrirChamadosColab(e.currentTarget.open)}>
        <summary>Entregadores que você chamou em {rotuloSemana} ({lista ? inteiro(lista.total) : inteiro(totalContatos)})</summary>
        <div className="detalhes-admin-corpo">
          <div className="toolbar filtros-central">
            <label>Buscar<input value={busca} placeholder="Buscar" onChange={e => setBusca(e.target.value)} /></label>
            {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true" /> {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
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
                  <td><b>{item.resultado}</b>{item.canal ? <> <span className={'badge ' + classeCanal(item.canal)}>{item.canal}</span></> : null}{item.topico && <small className="block">{nomeCurtoTopico[item.topico] || item.topico}</small>}</td>
                  <td>{item.observacao || <small className="texto-suave">—</small>}</td>
                  <td>{dataHoraBR(item.criado_em)}</td>
                </tr>)}</tbody>
              </table></div>
              {lista.total > lista.limite && <div className="toolbar paginacao-central">
                <small>{inteiro(lista.total)} registros · página {pagina + 1} de {Math.max(1, Math.ceil(lista.total / lista.limite))}</small>
                <button type="button" disabled={pagina === 0} onClick={() => setPagina(pagina - 1)}>Anterior</button>
                <button type="button" disabled={(pagina + 1) * lista.limite >= lista.total} onClick={() => setPagina(pagina + 1)}>Próxima</button>
              </div>}
            </>}
        </div>
      </details>
    </>}
  </section>
}

export function PainelAtendimentos({ db, versao, equipe, abrir, abrirLog, verCarteira, gerenciar, pracas = [] }) {
  const [semana, setSemana] = useState(() => segundaFeira(hoje()))
  const [autor, setAutor] = useState('')
  const [equipeId, setEquipeId] = useState('')
  const [praca, setPraca] = useState('')
  const [prioridade, setPrioridade] = useState('')
  const [ocultos, setOcultos] = useState([])
  const [editandoOcultos, setEditandoOcultos] = useState(false)
  const [topicoFiltro, setTopicoFiltro] = useState('')
  const [buscaLista, setBuscaLista] = useState('')
  const [paginaLista, setPaginaLista] = useState(0)
  const [abrirChamados, setAbrirChamados] = useState(false)
  const [abrirProva, setAbrirProva] = useState(false)
  const [tipoEvolucao, setTipoEvolucao] = useState('voltaram_validos')
  const [paginaEvolucao, setPaginaEvolucao] = useState(0)

  useEffect(() => {
    try {
      const salvo = JSON.parse(localStorage.getItem('retencao-dashboard-ocultos') || '[]')
      if (Array.isArray(salvo)) setOcultos(salvo)
    } catch {}
  }, [])

  useEffect(() => {
    setPaginaLista(0)
  }, [semana, autor, praca, prioridade, equipeId, topicoFiltro, buscaLista])

  useEffect(() => {
    setPaginaEvolucao(0)
  }, [semana, autor, praca, prioridade, equipeId, tipoEvolucao])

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

  function abrirTipoProva(tipo) {
    if (abrirProva && tipoEvolucao === tipo) {
      setAbrirProva(false)
      return
    }
    setTipoEvolucao(tipo)
    setPaginaEvolucao(0)
    setAbrirProva(true)
  }

  const consulta = useConsulta(db, 'painel_atendimentos', {
    p_semana: semana, p_autor: autor || null, p_praca: praca.trim() || null,
    p_prioridade: prioridade || null, p_equipe_id: equipeId || null,
  }, versao)
  const insightsRes = useConsulta(db, 'resumo_semanal_insights', {
    p_semana: semana, p_autor: autor || null, p_praca: praca.trim() || null, p_prioridade: prioridade || null,
  }, versao)
  const chamadosRes = useConsulta(db, 'chamados_da_semana', abrirChamados ? {
    p_semana: semana, p_autor: autor || null, p_origem: 'retencao',
    p_topico: topicoFiltro || null, p_busca: buscaLista.trim() || null, p_pagina: paginaLista,
    p_praca: praca.trim() || null, p_prioridade: prioridade || null,
  } : null, versao)
  const provaRes = useConsulta(db, 'detalhe_evolucao_base', abrirProva ? {
    p_semana: semana, p_tipo: tipoEvolucao, p_autor: autor || null,
    p_praca: praca.trim() || null, p_prioridade: prioridade || null,
    p_equipe_id: equipeId || null, p_pagina: paginaEvolucao,
  } : null, versao)

  const dados = consulta?.dados
  const insights = insightsRes?.dados
  const listaChamados = chamadosRes?.dados
  const semanas = semanasDisponiveis()
  const rotuloSemana = semanas.find(s => s.segunda === semana)?.rotulo || semana
  const equipesDisponiveis = dados?.equipes || []

  const listaEquipe = dados?.equipe || []
  const todosColaboradores = listaEquipe
    .filter(p => p.papel !== 'analista_dados' && (autor || p.papel !== 'supervisor' || Number(p.atendidos) > 0 || Number(p.ativos_total ?? p.ainda_atribuidos ?? 0) > 0))
    .sort((a, b) => (Number(b.atendidos || 0) - Number(a.atendidos || 0)) || (Number(b.ativos_total ?? b.ainda_atribuidos ?? 0) - Number(a.ativos_total ?? a.ainda_atribuidos ?? 0)) || a.nome.localeCompare(b.nome))

  const colaboradoresVisiveis = todosColaboradores.filter(p => !ocultos.includes(p.id))

  // Melhor taxa justa: voltaram c/ contato válido / elegiveis_credito (mínimo 5 elegíveis)
  let melhorTaxaId = null
  let melhorTaxa = 0
  for (const p of colaboradoresVisiveis) {
    const eleg = Number(p.elegiveis_credito || 0)
    const volt = Number(p.voltaram_a_rodar || 0)
    if (eleg >= 5 && volt > 0) {
      const taxa = volt / eleg
      if (taxa > melhorTaxa) { melhorTaxa = taxa; melhorTaxaId = p.id }
    }
  }

  const resumo = dados?.resumo_semana || {
    atendidos: listaEquipe.reduce((s, p) => s + Number(p.atendidos || 0), 0),
    tentativas: listaEquipe.reduce((s, p) => s + Number(p.tentativas || 0), 0),
    responderam: listaEquipe.reduce((s, p) => s + Number(p.responderam || 0), 0),
    resultados: listaEquipe.reduce((acc, p) => {
      for (const [k, v] of Object.entries(p.resultados || {})) acc[k] = (acc[k] || 0) + Number(v || 0)
      return acc
    }, {}),
  }
  const comp = dados?.comparativo_base
  const totalTentativas = Number(resumo.tentativas || 0)
  const qtdSemResposta = Number(resumo.resultados?.['Sem resposta'] || 0)
  const pctSemResposta = pct(qtdSemResposta, totalTentativas)
  const taxaRespUnicos = pct(resumo.responderam, resumo.atendidos)
  const resultadosOrdenados = Object.entries(resumo.resultados || {})
    .filter(([, q]) => Number(q) > 0)
    .sort((a, b) => Number(b[1]) - Number(a[1]))
  const maxResultado = Math.max(1, ...resultadosOrdenados.map(([, q]) => Number(q)))

  const topicos = insights?.topicos || []
  const totalMotivos = Number(insights?.resumo?.topicos_entregadores_unicos ?? insights?.resumo?.retencao_entregadores ?? 0)
  const maxMotivo = Math.max(1, ...topicos.map(t => Number(t.total || 0)))

  const evolucaoLinhas = comp?.disponivel ? [
    { tipo: 'melhoraram', rotulo: 'Melhoraram', valor: Number(comp.melhoraram || 0), cor: 'azul' },
    { tipo: 'pioraram', rotulo: 'Pioraram', valor: Number(comp.pioraram || 0), cor: 'vermelho' },
    { tipo: 'saidos_risco', rotulo: 'Saíram do risco', valor: Number(comp.foram_monitoramento || 0), cor: 'azul' },
    { tipo: 'voltaram', rotulo: 'Voltaram (base)', valor: Number(comp.voltaram_a_rodar || 0), cor: 'azul' },
    { tipo: 'voltaram_validos', rotulo: 'Voltaram · contato válido', valor: Number(comp.voltaram_atendidos || 0), cor: 'verde' },
    { tipo: 'voltaram_organicos', rotulo: 'Voltaram (orgânicos)', valor: Number(comp.voltaram_organicos || 0), cor: 'neutro' },
  ] : []
  const maxEvolucao = Math.max(1, ...evolucaoLinhas.map(l => l.valor))

  return <section className="exec-dashboard">
    <section className="panel exec-filtros">
      <div className="exec-topo">
        <h2>Retenção de Frota{praca.trim() ? ' · ' + praca.trim() : ''}</h2>
        <div className="toolbar">
          <span className="exec-semana-tag">{rotuloSemana} · {periodoSemanaBR(semana)}</span>
          <button type="button" className="btn-ocultar-colab" aria-expanded={editandoOcultos} onClick={() => setEditandoOcultos(v => !v)}>
            <EyeOff size={14} strokeWidth={1.5} aria-hidden="true" /> Ocultar colaboradores{ocultos.length > 0 ? ' (' + ocultos.length + ')' : ''}
          </button>
        </div>
      </div>

      <div className="toolbar filtros-central">
        <label>Semana<select value={semana} onChange={e => setSemana(e.target.value)}>
          {semanas.map(({ segunda, rotulo }) => <option key={segunda} value={segunda}>{rotulo} ({periodoSemanaBR(segunda)})</option>)}
        </select></label>
        {equipesDisponiveis.length > 0 && (
          <label>Equipe<select value={equipeId} onChange={e => { setEquipeId(e.target.value); setAutor('') }}>
            <option value="">Todas as equipes</option>
            {equipesDisponiveis.map(eq => <option key={eq.id} value={eq.id}>{eq.nome}</option>)}
          </select></label>
        )}
        <label>Colaborador<select value={autor} onChange={e => setAutor(e.target.value)}>
          <option value="">Toda a equipe</option>
          {equipe.map(p => <option key={p.id} value={p.id}>{p.nome}</option>)}
        </select></label>
        <label>Praça<select value={praca} onChange={e => setPraca(e.target.value)}>
          <option value="">Todas</option>
          {praca && !pracas.includes(praca) && <option value={praca}>{praca}</option>}
          {pracas.map(p => <option key={p} value={p}>{p}</option>)}
        </select></label>
        <label>Prioridade<select value={prioridade} onChange={e => setPrioridade(e.target.value)}>
          <option value="">Todas</option><option value="alta">Alta</option><option value="media">Média</option><option value="reativacao">Reativação</option><option value="monitoramento">Monitoramento</option>
        </select></label>
        {(autor || equipeId || praca || prioridade) && <button type="button" onClick={() => { setAutor(''); setEquipeId(''); setPraca(''); setPrioridade('') }}>Limpar</button>}
      </div>

      {editandoOcultos && <div className="exec-ocultos-box">
        <div className="exec-ocultos-topo">
          <small>Marque quem deseja <b>ocultar</b> nos cards de colaboradores abaixo:</small>
          {ocultos.length > 0 && <button type="button" onClick={mostrarTodos}><Eye size={13} strokeWidth={1.5} aria-hidden="true" /> Mostrar todos</button>}
        </div>
        <div className="exec-ocultos-lista">
          {todosColaboradores.map(p => {
            const estaOculto = ocultos.includes(p.id)
            return <label key={p.id} className={'exec-oculto-chip' + (estaOculto ? ' oculto' : '')}>
              <input type="checkbox" checked={estaOculto} onChange={() => alternarOculto(p.id)} />
              <span>{p.nome}</span>
            </label>
          })}
        </div>
      </div>}
    </section>

    {consulta?.erro ? <p className="erro" role="alert">{consulta.erro}</p> : !dados ? <p role="status">Carregando indicadores…</p> : <>
      <section className="panel exec-contexto" aria-label="Contexto das semanas">
        <span><b>Atendimentos:</b> {periodoSemanaBR(semana)} <small>(ações registradas na semana · inclui follow-up de semanas anteriores)</small></span>
        {comp?.disponivel && <>
          <span><b>Evolução medida:</b> {semanaCurta(comp.semana_anterior)} → {semanaCurta(comp.semana_atual)}{comp.parcial ? ' (Parcial)' : ''}</span>
          <span><b>Crédito de retorno:</b> contatos até {diaAntesSemanaBR(comp.semana_atual)} <small>(os de {semanaCurta(rotuloSemana)} entram após fechar {semanaCurta(rotuloSemana)})</small></span>
          {rotuloSemana !== comp.semana_atual && <span className="exec-contexto-nota">Saídas da importação ficam na semana da foto ({semanaCurta(comp.semana_atual)}).</span>}
        </>}
      </section>
      {/* 1) 4 KPIs enxutos de leitura em 10s */}
      <div className="exec-kpis">
        <div className="exec-kpi">
          <small>Entregadores únicos</small>
          <strong>{inteiro(resumo.atendidos)}</strong>
          <div className="exec-kpi-rodape">
            <Delta atual={resumo.atendidos} anterior={resumo.atendidos_anterior} />
            <small className="exec-kpi-sub">inclui follow-ups</small>
          </div>
        </div>
        <div className="exec-kpi">
          <small>Taxa de resposta</small>
          <strong>{Number(resumo.atendidos || 0) > 0 ? taxaRespUnicos + '%' : '—'}</strong>
          <div className="exec-kpi-rodape">
            <small className="exec-kpi-sub">{inteiro(resumo.responderam)} de {inteiro(resumo.atendidos)} únicos</small>
          </div>
        </div>
        <div className="exec-kpi">
          <small>{comp?.disponivel ? `Voltaram · ${semanaCurta(comp.semana_anterior)} → ${semanaCurta(comp.semana_atual)}${comp.parcial ? ' (Parcial)' : ''}` : 'Voltaram (contato válido)'}</small>
          <strong>{comp?.disponivel ? inteiro(comp.voltaram_atendidos) : '—'}</strong>
          {comp?.disponivel && <div className="exec-kpi-rodape">
            <small className="exec-kpi-sub">de {inteiro(comp.voltaram_a_rodar)} na base{Number(comp.voltaram_a_rodar) > 0 ? ` (${pct(comp.voltaram_atendidos, comp.voltaram_a_rodar)}%)` : ''} · até {diaAntesSemanaBR(comp.semana_atual)}</small>
          </div>}
        </div>
        <div className="exec-kpi">
          <small>Tentativas de contato</small>
          <strong>{inteiro(totalTentativas)}</strong>
          <div className="exec-kpi-rodape">
            <Delta atual={totalTentativas} anterior={resumo.tentativas_anterior} />
            <small className="exec-kpi-sub">{totalTentativas > 0 ? `${pctSemResposta}% sem resposta (tentativas)` : 'sem tentativas'}</small>
          </div>
        </div>
      </div>

      {/* 2) Painel duplo: Resultado dos atendimentos | Evolução da base (barras clicáveis) */}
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
                  <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + (isVermelho ? 'vermelho' : 'azul')} style={{ width: largura + '%' }} /></div>
                  <span className="exec-barra-valor">{inteiro(qtd)} · {pct(qtd, totalTentativas)}%</span>
                </div>
              })}
            </div> : <p className="sem-registro">Nenhum contato registrado em {rotuloSemana}.</p>}
          </div>

          <div>
            <h3>
              {comp?.disponivel
                ? `Evolução da base ${semanaCurta(comp.semana_anterior)} → ${semanaCurta(comp.semana_atual)}${comp.parcial ? ' (Parcial)' : ''} (${inteiro(comp.comparados)})`
                : 'Evolução da base (Power BI)'}
            </h3>
            {comp?.disponivel ? <>
              <div className="exec-barras exec-barras-evolucao">
                {evolucaoLinhas.map(l => {
                  const largura = Math.max(l.valor > 0 ? 3 : 0, Math.round((l.valor / maxEvolucao) * 100))
                  const ativo = abrirProva && tipoEvolucao === l.tipo
                  return <div key={l.tipo} className={'exec-barra-linha clicavel' + (ativo ? ' ativa' : '')}
                    onClick={() => abrirTipoProva(l.tipo)}
                    title={l.tipo === 'voltaram_validos' && Number(comp.voltaram_a_rodar) > 0
                      ? `${inteiro(l.valor)} de ${inteiro(comp.voltaram_a_rodar)} que voltaram (${pct(l.valor, comp.voltaram_a_rodar)}%)`
                      : `${inteiro(l.valor)} de ${inteiro(comp.comparados)} comparados (${pctExibicao(l.valor, comp.comparados)})`}
                    role="button" tabIndex={0} onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); abrirTipoProva(l.tipo) } }}>
                    <span className="exec-barra-rotulo">{l.rotulo}</span>
                    <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + l.cor} style={{ width: largura + '%' }} /></div>
                    <span className="exec-barra-valor">{inteiro(l.valor)} · {pctExibicao(l.valor, Math.max(1, comp.comparados))}</span>
                  </div>
                })}
              </div>
              <p className="exec-nota">
                Regra: ≥ 1 pedido ou ≥ 1,0h · crédito = contato engajado até 45d antes da semana · Δ faixa, ±1 pedido ou ±1,0h. Clique em uma barra para ver a prova nominal.
              </p>
            </> : <p className="sem-registro">Importe ao menos 2 semanas fechadas para visualizar a evolução da base.</p>}
          </div>
        </div>
      </section>

      {resumo.por_canal?.length > 0 && (
        <section className="panel exec-bloco">
          <h3>Retorno por canal ({rotuloSemana})</h3>
          <BlocoCanais canais={resumo.por_canal} />
        </section>
      )}

      {comp?.disponivel && (
        <details className="panel detalhes-admin" open={abrirProva} onToggle={e => setAbrirProva(e.currentTarget.open)}>
          <summary>Prova da evolução da base · {semanaCurta(comp.semana_anterior)} → {semanaCurta(comp.semana_atual)} · contatos até {diaAntesSemanaBR(comp.semana_atual)} ({rotuloTipoEvolucao[tipoEvolucao] || 'Voltaram · contato válido'})</summary>
          <div className="detalhes-admin-corpo">
            <div className="toolbar visualizacao exec-prova-abas">
              {evolucaoLinhas.map(l => (
                <button key={l.tipo} type="button" aria-pressed={tipoEvolucao === l.tipo} onClick={() => { setTipoEvolucao(l.tipo); setPaginaEvolucao(0) }}>
                  {l.rotulo} ({inteiro(l.valor)})
                </button>
              ))}
            </div>
            <TabelaProvaEvolucao consulta={provaRes} pagina={paginaEvolucao} mudarPagina={setPaginaEvolucao} abrirCaso={abrir} />
          </div>
        </details>
      )}

      {dados.saidas_automaticas && (Number(dados.saidas_automaticas.saiu_monitoramento) > 0 || Number(dados.saidas_automaticas.inativo_longo) > 0 || Number(dados.saidas_automaticas.saiu_base) > 0) && (
        <section className="panel saidas-strip" aria-label="Saídas automáticas da semana">
          <small className="mix-label">Saídas automáticas (foto {rotuloSemana}):</small>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_monitoramento')}>Monitoramento (1 sem.) · <b>{inteiro(dados.saidas_automaticas.saiu_monitoramento)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('inativo_longo')}>Inativo longo (9+ sem.) · <b>{inteiro(dados.saidas_automaticas.inativo_longo)}</b></button>
          <button type="button" className="mix-chip" onClick={() => abrirLog?.('saiu_base')}>Saiu da base · <b>{inteiro(dados.saidas_automaticas.saiu_base)}</b></button>
          {Number(dados.saidas_automaticas.da_equipe) > 0 && <small className="texto-suave">({inteiro(dados.saidas_automaticas.da_equipe)} saíram da mesa da equipe)</small>}
        </section>
      )}

      {/* 3) Motivos relatados */}
      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Motivos relatados ({inteiro(totalMotivos)} entregadores únicos)</h3>
          {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true" /> Limpar: {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
        </div>
        <p className="exec-nota espaco-abaixo-12">
          Quem informou motivo real na semana sai de Sem retorno / não atendeu (ainda pode aparecer em mais de um motivo real).{equipeId && !autor ? ' Com filtro de Equipe sem colaborador selecionado, este bloco mostra toda a carteira visível.' : ''}
        </p>
        {topicos.length ? <div className="exec-barras exec-barras-motivos">
          {topicos.map(t => {
            const isVermelho = t.topico === 'Sem retorno / não atendeu'
            const largura = Math.max(3, Math.round((Number(t.total) / maxMotivo) * 100))
            const ativo = topicoFiltro === t.topico
            return <div key={t.topico} className={'exec-barra-linha clicavel' + (ativo ? ' ativa' : '')}
              onClick={() => { setTopicoFiltro(ativo ? '' : t.topico); if (!ativo) setAbrirChamados(true) }}
              role="button" tabIndex={0} onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setTopicoFiltro(ativo ? '' : t.topico); if (!ativo) setAbrirChamados(true) } }}>
              <span className="exec-barra-rotulo" title={t.topico}>{nomeCurtoTopico[t.topico] || t.topico}</span>
              <div className="exec-barra-trilha"><div className={'exec-barra-fill ' + (isVermelho ? 'vermelho' : 'azul')} style={{ width: largura + '%' }} /></div>
              <span className="exec-barra-valor exec-barra-valor-curto">{inteiro(t.total)}</span>
            </div>
          })}
        </div> : <p className="sem-registro">Nenhum motivo classificado em {rotuloSemana}.</p>}
      </section>

      {/* 4) Por colaborador */}
      <section className="panel exec-bloco">
        <div className="exec-topo-bloco">
          <h3>Por colaborador</h3>
          <div className="toolbar">
            <span className="pill">Carteira ativa: {inteiro(colaboradoresVisiveis.reduce((s, p) => s + Number(p.ativos_total ?? p.ainda_atribuidos ?? 0), 0))} casos</span>
            {ocultos.length > 0 && <button type="button" onClick={mostrarTodos}><Eye size={13} strokeWidth={1.5} aria-hidden="true" /> Mostrar {ocultos.length} oculto(s)</button>}
          </div>
        </div>
        {!colaboradoresVisiveis.length ? <p className="sem-registro">Nenhum colaborador visível neste recorte.</p> :
          (() => {
            const temMediana = colaboradoresVisiveis.some(p => p.mediana_horas != null)
            return <div className="exec-colab-grid">
              {colaboradoresVisiveis.map(p => {
                const ehMelhor = comp?.disponivel && p.id === melhorTaxaId
                const selecionado = autor === p.id
                const ativos = Number(p.ativos_total ?? p.ainda_atribuidos ?? 0)
                const eleg = Number(p.elegiveis_credito || 0)
                const venc = Number(p.vencidos || 0)
                const semTent = Number(p.sem_tentativa || 0)
                const naoVistos = Number(p.novos_nao_vistos || 0)
                const temPendencia = venc > 0 || semTent > 0 || naoVistos > 0
                return <div key={p.id} className={'exec-colab-card' + (ehMelhor ? ' destaque-taxa' : '') + (selecionado ? ' selecionado' : '')}>
                  <button type="button" className="exec-colab-card-btn"
                    aria-pressed={selecionado}
                    onClick={() => setAutor(selecionado ? '' : p.id)}
                    title={p.nome + ' — ' + inteiro(p.atendidos) + ' chamados em ' + semanaCurta(rotuloSemana) + ' (inclui casos que já saíram da carteira) · ' + inteiro(ativos) + ' ativos agora'}>
                    <div className="exec-colab-head">
                      <b>{primeiroNome(p.nome)}</b>
                      {ehMelhor && <span className="badge badge-destaque">Melhor taxa</span>}
                    </div>
                    <div className="exec-colab-esforco">
                      <span><b>{inteiro(p.atendidos)}</b> chamados em {semanaCurta(rotuloSemana)}</span>
                      <small>{inteiro(ativos)} ativos agora</small>
                    </div>
                    <div className="exec-colab-retorno">
                      <span className="exec-colab-bloco-label">
                        {comp?.disponivel ? `Retorno ${semanaCurta(comp.semana_anterior)} → ${semanaCurta(comp.semana_atual)} · até ${diaAntesSemanaBR(comp.semana_atual)}` : 'Retorno fechado'}
                      </span>
                      <div className="exec-colab-hero">
                        <strong>{comp?.disponivel ? inteiro(p.voltaram_a_rodar) : '—'}</strong>
                        <span>voltaram</span>
                      </div>
                      <span className="exec-colab-sub">
                        {eleg > 0
                          ? `de ${inteiro(eleg)} elegíveis${comp?.disponivel ? ` (${pct(p.voltaram_a_rodar, eleg)}%)` : ''}`
                          : '0 elegíveis'}
                      </span>
                    </div>
                    <dl className="exec-colab-metrics">
                      <dt>Resposta ({semanaCurta(rotuloSemana)})</dt>
                      <dd>{Number(p.atendidos || 0) > 0 ? pct(p.responderam, p.atendidos) + '%' : '—'}</dd>
                      <dt>Melhoraram{comp?.disponivel ? ` (${semanaCurta(comp.semana_atual)})` : ''}</dt>
                      <dd>{inteiro(p.melhoraram || 0)}</dd>
                      {temMediana && <>
                        <dt>1º contato</dt>
                        <dd>{p.mediana_horas != null ? numero(p.mediana_horas) + 'h' : '—'}</dd>
                      </>}
                    </dl>
                    {temPendencia && <div className="exec-colab-pendencias">
                      {venc > 0 && <span className="alerta-negativo">{inteiro(venc)} {venc === 1 ? 'vencido' : 'vencidos'}</span>}
                      {semTent > 0 && <span>{inteiro(semTent)} sem tentativa</span>}
                      {naoVistos > 0 && <span>{inteiro(naoVistos)} {naoVistos === 1 ? 'não visto' : 'não vistos'}</span>}
                    </div>}
                  </button>
                  <button type="button" className="exec-colab-hide" aria-label={'Ocultar ' + p.nome} title={'Ocultar ' + p.nome}
                    onClick={() => alternarOculto(p.id)}>
                    <EyeOff size={14} strokeWidth={1.5} aria-hidden="true" />
                  </button>
                </div>
              })}
            </div>
          })()}
        {autor && (verCarteira || gerenciar) && <div className="toolbar exec-colab-acoes">
          {verCarteira && <button type="button" onClick={() => verCarteira(autor)}>Ver carteira de {primeiroNome(equipe.find(e => e.id === autor)?.nome)}</button>}
          {gerenciar && <button type="button" onClick={() => gerenciar(autor)}>Gerenciar lotes</button>}
        </div>}
      </section>

      {/* 5) Detalhamentos recolhíveis e lazy */}
      <details className="panel detalhes-admin" open={abrirChamados} onToggle={e => setAbrirChamados(e.currentTarget.open)}>
        <summary>Ver entregadores chamados em {rotuloSemana} ({listaChamados ? inteiro(listaChamados.total) : inteiro(totalTentativas)})</summary>
        <div className="detalhes-admin-corpo">
          {equipeId && !autor && <p className="exec-nota">Com filtro de Equipe sem colaborador selecionado, esta lista exibe toda a carteira visível.</p>}
          <div className="toolbar filtros-central">
            <label>Buscar<input value={buscaLista} placeholder="Buscar" onChange={e => setBuscaLista(e.target.value)} /></label>
            {topicoFiltro && <button type="button" onClick={() => setTopicoFiltro('')}><X size={14} strokeWidth={1.5} aria-hidden="true" /> {nomeCurtoTopico[topicoFiltro] || topicoFiltro}</button>}
          </div>
          {chamadosRes?.erro ? <p className="erro" role="alert">{chamadosRes.erro}</p> :
            !listaChamados ? <p role="status">Carregando chamados…</p> :
            !listaChamados.itens.length ? <p className="sem-registro">Nenhum registro neste recorte.</p> : <>
              <div className="table"><table className="carteira-lista">
                <thead><tr><th>Entregador</th><th>Resultado / Motivo</th><th>Observação</th><th>Colaborador</th><th>Quando</th></tr></thead>
                <tbody>{listaChamados.itens.map(item => <tr key={item.evento_id} className="caso-linha" onClick={() => abrir?.({
                  id: item.registro_id, entregador_id: item.entregador_id, nome_entregador: item.nome,
                  praca: item.praca, etapa: item.etapa, aberto: item.aberto, responsavel_id: item.responsavel_id,
                  semana_entrada: item.semana_entrada, motivo: item.motivo, prioridade: item.prioridade, proximo_contato: item.proximo_contato,
                })}>
                  <th scope="row"><b>{item.nome}</b><small className="block">{item.registro_id.slice(0, 12)}{item.praca ? ' · ' + item.praca : ''}</small></th>
                  <td><b>{item.resultado}</b>{item.canal ? <> <span className={'badge ' + classeCanal(item.canal)}>{item.canal}</span></> : null}{item.topico && <small className="block">{nomeCurtoTopico[item.topico] || item.topico}</small>}</td>
                  <td>{item.observacao || <small className="texto-suave">—</small>}</td>
                  <td>{item.autor_nome}</td>
                  <td>{dataHoraBR(item.criado_em)}</td>
                </tr>)}</tbody>
              </table></div>
              {listaChamados.total > listaChamados.limite && <div className="toolbar paginacao-central">
                <small>{inteiro(listaChamados.total)} registros · página {paginaLista + 1} de {Math.max(1, Math.ceil(listaChamados.total / listaChamados.limite))}</small>
                <button type="button" disabled={paginaLista === 0} onClick={() => setPaginaLista(paginaLista - 1)}>Anterior</button>
                <button type="button" disabled={(paginaLista + 1) * listaChamados.limite >= listaChamados.total} onClick={() => setPaginaLista(paginaLista + 1)}>Próxima</button>
              </div>}
            </>}
        </div>
      </details>

      <details className="panel detalhes-admin">
        <summary>Ver casos que precisam de ação agora ({dados.fila_total > (dados.fila?.length || 0) ? `mostrando ${inteiro(dados.fila?.length || 0)} de ${inteiro(dados.fila_total)}` : inteiro(dados.fila_total ?? dados.fila?.length ?? 0)})</summary>
        <div className="detalhes-admin-corpo">
          {dados.fila?.length ? <Fila casos={dados.fila} abrir={abrir} equipe /> : <p>Nenhum caso pendente no recorte.</p>}
        </div>
      </details>
    </>}
  </section>
}
