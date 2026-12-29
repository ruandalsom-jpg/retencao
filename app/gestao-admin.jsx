'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import { ArrowRightLeft, Calendar, CheckCircle2, ClipboardList, Plus, Trash2, User, ArrowRight, RotateCcw } from 'lucide-react'
import { hoje, normalize, traduzirErro } from './operacao.mjs'
import { DialogoConfirmacao } from './confirmacao'

const camposCaso = 'id,entregador_id,motivo,prioridade,prioridade_atual,semana_entrada,ultima_semana,praca,responsavel_id,etapa,proximo_contato,nome_entregador:dados_origem->>NomeDriver'
const etapasAbertasNome = { novo: 'Novos casos', em_contato: 'Em contato', aguardando: 'Aguardando retorno' }
const statusDemanda = { a_fazer: 'A fazer', em_andamento: 'Em andamento', concluido: 'Concluído' }
const prioridadesDemanda = { alta: 'Alta', media: 'Média', baixa: 'Baixa' }
const limitePagina = 20

const inteiro = v => Number(v || 0).toLocaleString('pt-BR')
const dataBR = v => v ? String(v).slice(0, 10).split('-').reverse().join('/') : '—'
const variantesPrio = p => p === 'Média' ? ['Média', 'Media'] : p === 'Reativação' ? ['Reativação', 'Reativacao'] : [p]

function Badge({ valor }) {
  const chave = normalize(valor).replace(/[^a-z0-9]+/g, '-')
  return <span className={'badge badge-' + chave}>{{ media: 'Média', reativacao: 'Reativação' }[chave] || valor || '—'}</span>
}

export function EspacoAdmin({ db, equipe, versao, abrir, concluido, podeMoverMassa = true, podeDemandas = true, pracas = [] }) {
  const [subaba, setSubaba] = useState(podeMoverMassa ? 'mover' : 'demandas')
  const abaAtiva = subaba === 'mover' && !podeMoverMassa ? 'demandas' : subaba === 'demandas' && !podeDemandas ? 'mover' : subaba

  return (
    <section className="admin-workspace">
      <div className="toolbar visualizacao admin-subabas" aria-label="Ferramentas de gestão">
        {podeMoverMassa && (
          <button type="button" aria-pressed={abaAtiva === 'mover'} onClick={() => setSubaba('mover')}>
            <ArrowRightLeft size={16} strokeWidth={1.5} aria-hidden="true" /> Mover casos em massa
          </button>
        )}
        {podeDemandas && (
          <button type="button" aria-pressed={abaAtiva === 'demandas'} onClick={() => setSubaba('demandas')}>
            <ClipboardList size={16} strokeWidth={1.5} aria-hidden="true" /> Quadro de demandas
          </button>
        )}
      </div>

      {abaAtiva === 'mover' && podeMoverMassa ? (
        <MovimentacaoMassa db={db} versaoExterna={versao} abrir={abrir} concluido={concluido} pracas={pracas} />
      ) : podeDemandas ? (
        <QuadroDemandas db={db} equipe={equipe} pracas={pracas} />
      ) : (
        <section className="panel"><p>Seu cargo não possui permissão para esta área.</p></section>
      )}
    </section>
  )
}

function MovimentacaoMassa({ db, versaoExterna, abrir, concluido, pracas = [] }) {
  const [cargas, setCargas] = useState([])
  const [semResponsavelTotal, setSemResponsavelTotal] = useState(0)
  const [origem, setOrigem] = useState('')
  const [destino, setDestino] = useState('')
  const [filtros, setFiltros] = useState({ etapa: '', prioridade: '', praca: '', busca: '' })
  const [pagina, setPagina] = useState(0)
  const [total, setTotal] = useState(0)
  const [casos, setCasos] = useState([])
  const [selecionados, setSelecionados] = useState([])
  const [titulo, setTitulo] = useState('')
  const [carregando, setCarregando] = useState(false)
  const [salvando, setSalvando] = useState(false)
  const [progresso, setProgresso] = useState('')
  const [erro, setErro] = useState('')
  const [aviso, setAviso] = useState('')
  const [versao, setVersao] = useState(0)
  const trava = useRef(false)

  useEffect(() => {
    if (!aviso) return
    const timer = setTimeout(() => setAviso(''), 5000)
    return () => clearTimeout(timer)
  }, [aviso])

  // Carrega carga atual de cada colaborador + contagem de casos sem responsável
  useEffect(() => {
    let ativo = true
    Promise.all([
      db.rpc('carga_colaboradores'),
      db.from('casos').select('id', { count: 'exact', head: true }).eq('aberto', true).is('responsavel_id', null),
    ]).then(([cRes, livreRes]) => {
      if (!ativo) return
      if (cRes.error) setErro(cRes.error.message)
      else setCargas(cRes.data || [])
      if (!livreRes.error) setSemResponsavelTotal(livreRes.count || 0)
    })
    return () => { ativo = false }
  }, [db, versao, versaoExterna])

  const montarConsulta = useCallback(() => {
    let q = db.from('casos').select(camposCaso, { count: 'exact' })
      .eq('aberto', true)
      .order('ultima_semana', { ascending: false })
      .order('id')
    if (origem === 'livre') q = q.is('responsavel_id', null)
    else if (origem) q = q.eq('responsavel_id', origem)
    if (filtros.etapa) q = q.eq('etapa', filtros.etapa)
    if (filtros.prioridade) q = q.in('prioridade_atual', variantesPrio(filtros.prioridade))
    if (filtros.praca.trim()) q = q.ilike('praca', '%' + filtros.praca.trim() + '%')
    const trecho = filtros.busca.trim().replace(/[^\p{L}\p{N} ._-]/gu, '').trim()
    if (trecho) {
      q = q.or('id.ilike.%' + trecho + '%,entregador_id.ilike.%' + trecho + '%,motivo.ilike.%' + trecho + '%,dados_origem->>NomeDriver.ilike.%' + trecho + '%')
    }
    return q
  }, [db, origem, filtros])

  useEffect(() => {
    if (!origem) {
      setCasos([])
      setTotal(0)
      return
    }
    let ativo = true
    setCarregando(true)
    setErro('')
    montarConsulta()
      .range(pagina * limitePagina, (pagina + 1) * limitePagina - 1)
      .then(({ data, count, error }) => {
        if (!ativo) return
        if (error) { setErro(error.message); setCasos([]) }
        else { setCasos(data || []); setTotal(count || 0) }
      })
      .finally(() => { if (ativo) setCarregando(false) })
    return () => { ativo = false }
  }, [montarConsulta, origem, pagina, versao, versaoExterna])

  function trocarOrigem(novaOrigem) {
    setOrigem(novaOrigem)
    if (destino === novaOrigem) setDestino('')
    setPagina(0)
    setSelecionados([])
    setErro('')
    setAviso('')
  }

  function filtrar(campo, valor) {
    setFiltros(f => ({ ...f, [campo]: valor }))
    setPagina(0)
    setSelecionados([])
  }

  function alternarItem(item) {
    setSelecionados(atual =>
      atual.some(x => x.id === item.id)
        ? atual.filter(x => x.id !== item.id)
        : atual.length < 200 ? [...atual, item] : atual
    )
  }

  async function selecionarQuantidade(qtd) {
    if (!origem || trava.current) return
    trava.current = true
    setSalvando(true)
    setErro('')
    try {
      const limite = Math.min(qtd, 200)
      const { data, error } = await montarConsulta().range(0, limite - 1)
      if (error) throw error
      setSelecionados(data || [])
      setAviso(`Selecionados ${(data || []).length} casos para movimentação.`)
    } catch (e) {
      setErro(e.message || 'Não foi possível selecionar os casos.')
    } finally {
      trava.current = false
      setSalvando(false)
    }
  }

  async function executarMovimentacao() {
    if (trava.current || !selecionados.length || !destino || destino === origem) return
    trava.current = true
    setSalvando(true)
    setErro('')
    setAviso('')
    let movidos = 0
    const idsMovidos = new Set()
    try {
      const devolver = destino === 'livre'
      const nomeOrigem = origem === 'livre' ? 'Sem responsável' : cargas.find(c => c.id === origem)?.nome || 'origem'
      const nomeDestino = devolver ? 'Sem responsável' : cargas.find(c => c.id === destino)?.nome || 'destino'
      const baseTitulo = titulo.trim().slice(0, 112) || (devolver ? `Devolução de ${nomeOrigem}` : `Transferência · ${nomeOrigem} → ${nomeDestino}`).slice(0, 112)

      // Divide automaticamente em lotes de 50 (limite seguro do banco)
      const blocos = []
      for (let i = 0; i < selecionados.length; i += 50) {
        blocos.push(selecionados.slice(i, i + 50))
      }

      for (let i = 0; i < blocos.length; i++) {
        const lote = blocos[i].map(({ id, responsavel_id }) => ({ id, responsavel_id }))
        if (blocos.length > 1) setProgresso(`Movendo lote ${i + 1} de ${blocos.length}…`)
        const { error } = devolver
          ? await db.rpc('remover_atribuicoes', { p_casos: lote })
          : await db.rpc('distribuir_lote', {
              p_casos: lote,
              p_responsavel: destino,
              p_titulo: blocos.length > 1 ? `${baseTitulo} (${i + 1}/${blocos.length})` : baseTitulo,
            })
        if (error) throw error
        for (const item of lote) idsMovidos.add(item.id)
        movidos += lote.length
      }

      setSelecionados([])
      setTitulo('')
      setVersao(v => v + 1)
      setAviso(
        devolver
          ? `${inteiro(movidos)} casos devolvidos para Sem responsável.`
          : `${inteiro(movidos)} casos movidos de ${nomeOrigem} para ${nomeDestino}.`
      )
      concluido?.()
    } catch (e) {
      if (movidos > 0) {
        setSelecionados(atual => atual.filter(x => !idsMovidos.has(x.id)))
        setVersao(v => v + 1)
        concluido?.()
        setErro(`${inteiro(movidos)} caso(s) já foram movidos antes da falha: ${traduzirErro(e, 'Erro ao mover o restante.')}`)
      } else {
        setErro(traduzirErro(e, 'Erro ao mover os casos.'))
      }
    } finally {
      trava.current = false
      setSalvando(false)
      setProgresso('')
    }
  }

  const infoOrigem = origem === 'livre'
    ? { id: 'livre', nome: 'Sem responsável', ativos: semResponsavelTotal }
    : cargas.find(c => c.id === origem)
  const infoDestino = destino === 'livre'
    ? { id: 'livre', nome: 'Sem responsável', ativos: semResponsavelTotal }
    : cargas.find(c => c.id === destino)

  return (
    <div className="mover-wrapper">
      {erro && <p className="erro" role="alert">{erro}</p>}
      {aviso && <p className="aviso" role="status">{aviso}</p>}

      {/* Passo 1 e 2: Escolha visual De -> Para */}
      <section className="panel mover-seletor">
        <div className="mover-colunas">
          <div>
            <h3>1. De qual carteira tirar?</h3>
            <p className="admin-sub">Escolha o colaborador de origem (ou a fila sem responsável).</p>
            <div className="mover-cards-pessoas">
              <button type="button" className={'mover-pessoa-card' + (origem === 'livre' ? ' ativo' : '')} onClick={() => trocarOrigem('livre')}>
                <b>Sem responsável</b>
                <small>{inteiro(semResponsavelTotal)} abertos</small>
              </button>
              {cargas.map(c => (
                <button key={c.id} type="button" className={'mover-pessoa-card' + (origem === c.id ? ' ativo' : '')} onClick={() => trocarOrigem(c.id)}>
                  <b>{c.nome}</b>
                  <small>{inteiro(c.ativos)} abertos{Number(c.novos) > 0 ? ' · ' + inteiro(c.novos) + ' novos' : ''}</small>
                </button>
              ))}
            </div>
          </div>

          <div className="mover-seta-meio" aria-hidden="true">
            <ArrowRight size={22} />
          </div>

          <div>
            <h3>2. Para quem enviar?</h3>
            <p className="admin-sub">Escolha o colaborador de destino ou devolva para a fila.</p>
            <div className="mover-cards-pessoas">
              <button type="button" disabled={origem === 'livre'} className={'mover-pessoa-card' + (destino === 'livre' ? ' ativo-destino' : '')} onClick={() => setDestino('livre')}>
                <b className="titulo-icone"><RotateCcw size={14} strokeWidth={1.5} aria-hidden="true" />Sem responsável</b>
                <small>Devolver à fila</small>
              </button>
              {cargas.map(c => (
                <button key={c.id} type="button" disabled={origem === c.id} className={'mover-pessoa-card' + (destino === c.id ? ' ativo-destino' : '')} onClick={() => setDestino(c.id)}>
                  <b>{c.nome}</b>
                  <small>{inteiro(c.ativos)} abertos</small>
                </button>
              ))}
            </div>
          </div>
        </div>
      </section>

      {/* Passo 3: Seleção de casos da origem */}
      {origem && (
        <section className="panel">
          <div className="admin-topo">
            <div>
              <h3>3. Selecione os casos de {infoOrigem?.nome}</h3>
              <p className="admin-sub">{inteiro(total)} casos abertos encontrados neste recorte · {inteiro(selecionados.length)} selecionado(s).</p>
            </div>
            <div className="toolbar">
              {[10, 25, 50, 100].map(q => (
                <button key={q} type="button" disabled={salvando || total === 0} onClick={() => selecionarQuantidade(q)}>
                  Selecionar {q}
                </button>
              ))}
              {selecionados.length > 0 && (
                <button type="button" disabled={salvando} onClick={() => setSelecionados([])}>Limpar seleção</button>
              )}
            </div>
          </div>

          <div className="toolbar filtros-central espaco-abaixo-12">
            <label>Etapa<select value={filtros.etapa} onChange={e => filtrar('etapa', e.target.value)}>
              <option value="">Todas abertas</option>
              {Object.entries(etapasAbertasNome).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select></label>
            <label>Prioridade<select value={filtros.prioridade} onChange={e => filtrar('prioridade', e.target.value)}>
              <option value="">Todas</option>
              {['Alta', 'Média', 'Reativação', 'Monitoramento'].map(p => <option key={p}>{p}</option>)}
            </select></label>
            <label>Praça<select value={filtros.praca} onChange={e => filtrar('praca', e.target.value)}>
              <option value="">Todas</option>
              {filtros.praca && !pracas.includes(filtros.praca) && <option value={filtros.praca}>{filtros.praca}</option>}
              {pracas.map(p => <option key={p} value={p}>{p}</option>)}
            </select></label>
            <label>Buscar<input value={filtros.busca} placeholder="Nome, caso, UUID ou motivo" onChange={e => filtrar('busca', e.target.value)} /></label>
          </div>

          {/* Barra resumo visual da movimentação */}
          {selecionados.length > 0 && (
            <div className="mover-resumo-bar">
              <div className="mover-preview-fluxo">
                <span className="mover-pill-pessoa">
                  <b>{infoOrigem?.nome}</b>
                  <small>{inteiro(infoOrigem?.ativos)} → {inteiro(Math.max(0, Number(infoOrigem?.ativos || 0) - selecionados.length))}</small>
                </span>
                <span className="mover-badge-qtd">{inteiro(selecionados.length)} {selecionados.length === 1 ? 'caso' : 'casos'} →</span>
                <span className="mover-pill-pessoa destino">
                  <b>{infoDestino ? infoDestino.nome : 'Escolha o destino acima'}</b>
                  {infoDestino && <small>{inteiro(infoDestino.ativos)} → {inteiro(Number(infoDestino.ativos || 0) + selecionados.length)}</small>}
                </span>
              </div>

              <div className="toolbar">
                {destino && destino !== 'livre' && (
                  <input value={titulo} maxLength={112} placeholder="Motivo / título do lote (opcional)" onChange={e => setTitulo(e.target.value)} className="input-min-230" />
                )}
                <button type="button" className="primary" disabled={salvando || !destino || destino === origem} onClick={executarMovimentacao}>
                  {salvando ? (progresso || 'Movendo…') : `Mover ${inteiro(selecionados.length)} ${selecionados.length === 1 ? 'caso' : 'casos'} agora`}
                </button>
              </div>
            </div>
          )}

          {carregando ? <p role="status">Carregando casos…</p> : !casos.length ? (
            <p className="sem-registro">Nenhum caso aberto encontrado para este filtro.</p>
          ) : (
            <>
              <div className="table">
                <table className="carteira-lista">
                  <thead>
                    <tr>
                      <th className="th-check">
                        <input type="checkbox" aria-label="Selecionar página"
                          checked={casos.length > 0 && casos.every(c => selecionados.some(s => s.id === c.id))}
                          onChange={e => {
                            if (e.target.checked) {
                              setSelecionados(atual => {
                                const mapa = new Map(atual.map(x => [x.id, x]))
                                for (const c of casos) if (mapa.size < 200) mapa.set(c.id, c)
                                return [...mapa.values()]
                              })
                            } else {
                              const idsPag = new Set(casos.map(c => c.id))
                              setSelecionados(atual => atual.filter(x => !idsPag.has(x.id)))
                            }
                          }} />
                      </th>
                      <th>Entregador / Caso</th>
                      <th>Etapa</th>
                      <th>Prioridade</th>
                      <th>Praça</th>
                      <th>Motivo</th>
                      <th>Última semana</th>
                    </tr>
                  </thead>
                  <tbody>
                    {casos.map(c => {
                      const marcado = selecionados.some(x => x.id === c.id)
                      return (
                        <tr key={c.id} className={'caso-linha' + (marcado ? ' linha-selecionada' : '')} onClick={() => alternarItem(c)}>
                          <td>
                            <input type="checkbox" checked={marcado} onChange={() => alternarItem(c)} onClick={e => e.stopPropagation()} aria-label={'Selecionar ' + c.id} />
                          </td>
                          <th scope="row">
                            <button type="button" className="caso-link" onClick={e => { e.stopPropagation(); abrir?.(c) }}>
                              {c.nome_entregador || c.id.slice(0, 12)}
                            </button>
                            <small className="block">{c.id.slice(0, 12)}</small>
                          </th>
                          <td><Badge valor={etapasAbertasNome[c.etapa] || c.etapa} /></td>
                          <td><Badge valor={c.prioridade_atual || c.prioridade} /></td>
                          <td>{c.praca}</td>
                          <td>{c.motivo}</td>
                          <td>{c.ultima_semana || c.semana_entrada}</td>
                        </tr>
                      )
                    })}
                  </tbody>
                </table>
              </div>
              {total > limitePagina && (
                <div className="toolbar paginacao-central">
                  <small>{inteiro(total)} casos · página {pagina + 1} de {Math.max(1, Math.ceil(total / limitePagina))}</small>
                  <button disabled={pagina === 0} onClick={() => setPagina(pagina - 1)}>Anterior</button>
                  <button disabled={(pagina + 1) * limitePagina >= total} onClick={() => setPagina(pagina + 1)}>Próxima</button>
                </div>
              )}
            </>
          )}
        </section>
      )}
    </div>
  )
}

function QuadroDemandas({ db, equipe, pracas = [] }) {
  const [demandas, setDemandas] = useState([])
  const [carregando, setCarregando] = useState(true)
  const [pendenteSql, setPendenteSql] = useState(false)
  const [salvando, setSalvando] = useState(false)
  const [erro, setErro] = useState('')
  const [aviso, setAviso] = useState('')
  const [versao, setVersao] = useState(0)
  const [arrastada, setArrastada] = useState(null)
  const [alvo, setAlvo] = useState('')
  const [filtroPrio, setFiltroPrio] = useState('')
  const [busca, setBusca] = useState('')
  const [demandaExcluir, setDemandaExcluir] = useState(null)

  useEffect(() => {
    if (!aviso) return
    const timer = setTimeout(() => setAviso(''), 4000)
    return () => clearTimeout(timer)
  }, [aviso])

  useEffect(() => {
    let ativo = true
    setCarregando(true)
    setErro('')
    db.from('demandas_admin')
      .select('id,titulo,descricao,status,prioridade,prazo,colaborador_id,praca,criado_em,concluido_em')
      .order('prazo', { ascending: true, nullsFirst: false })
      .order('criado_em', { ascending: false })
      .then(({ data, error }) => {
        if (!ativo) return
        if (error) {
          if (['PGRST205', '42P01'].includes(error.code)) setPendenteSql(true)
          else setErro(traduzirErro(error))
        } else {
          setPendenteSql(false)
          setDemandas(data || [])
        }
      })
      .finally(() => { if (ativo) setCarregando(false) })
    return () => { ativo = false }
  }, [db, versao])

  async function criar(evento) {
    evento.preventDefault()
    if (salvando) return
    const form = evento.currentTarget
    const d = Object.fromEntries(new FormData(form))
    setSalvando(true); setErro(''); setAviso('')
    try {
      const { error } = await db.rpc('criar_demanda_admin', {
        p_titulo: d.titulo,
        p_descricao: d.descricao || null,
        p_prioridade: d.prioridade || 'media',
        p_prazo: d.prazo || null,
        p_colaborador_id: d.colaborador_id || null,
        p_praca: d.praca || null,
      })
      if (error) throw error
      form.reset()
      setVersao(v => v + 1)
      setAviso('Demanda adicionada ao quadro.')
    } catch (e) {
      setErro(traduzirErro(e, 'Não foi possível criar a demanda.'))
    } finally { setSalvando(false) }
  }

  async function mover(id, novoStatus) {
    if (salvando) return
    setSalvando(true); setErro('')
    try {
      const { error } = await db.rpc('atualizar_demanda_admin', { p_id: id, p_status: novoStatus })
      if (error) throw error
      setVersao(v => v + 1)
    } catch (e) {
      setErro(traduzirErro(e, 'Não foi possível atualizar a demanda.'))
    } finally { setSalvando(false) }
  }

  async function confirmarExclusaoDemanda() {
    if (!demandaExcluir || salvando) return
    const id = demandaExcluir.id
    setDemandaExcluir(null)
    setSalvando(true); setErro('')
    try {
      const { error } = await db.rpc('excluir_demanda_admin', { p_id: id })
      if (error) throw error
      setVersao(v => v + 1)
      setAviso('Demanda removida.')
    } catch (e) {
      setErro(traduzirErro(e, 'Não foi possível remover a demanda.'))
    } finally { setSalvando(false) }
  }

  if (pendenteSql) {
    return (
      <section className="panel">
        <h2>Ativação do Quadro de Demandas pendente</h2>
        <p>O Quadro de Demandas ainda não foi ativado neste ambiente. Peça ao administrador para concluir a atualização no Supabase.</p>
        <button onClick={() => setVersao(v => v + 1)}>Verificar novamente</button>
      </section>
    )
  }

  const filtradas = demandas.filter(d => {
    if (filtroPrio && d.prioridade !== filtroPrio) return false
    if (busca.trim()) {
      const q = normalize(busca)
      const texto = normalize([d.titulo, d.descricao, d.praca].filter(Boolean).join(' '))
      if (!texto.includes(q)) return false
    }
    return true
  })

  return (
    <div className="demandas-wrapper">
      {erro && <p className="erro" role="alert">{erro}</p>}
      {aviso && <p className="aviso" role="status">{aviso}</p>}

      <section className="panel">
        <h3>Nova demanda</h3>
        <form onSubmit={criar} className="demanda-form">
          <div className="toolbar">
            <label className="label-flex-240">Título<input name="titulo" required maxLength={180} placeholder="Título da demanda" /></label>
            <label>Prioridade<select name="prioridade" defaultValue="media">
              <option value="alta">Alta</option>
              <option value="media">Média</option>
              <option value="baixa">Baixa</option>
            </select></label>
            <label>Prazo<input name="prazo" type="date" min={hoje()} /></label>
            <label>Colaborador<select name="colaborador_id" defaultValue="">
              <option value="">Nenhum</option>
              {equipe.map(c => <option key={c.id} value={c.id}>{c.nome}</option>)}
            </select></label>
            <label>Praça<select name="praca" defaultValue="">
              <option value="">Opcional</option>
              {pracas.map(p => <option key={p} value={p}>{p}</option>)}
            </select></label>
          </div>
          <div className="toolbar espaco-acima-12">
            <input name="descricao" maxLength={3000} placeholder="Notas / contexto rápido (opcional)" className="input-flex-320" />
            <button className="primary" disabled={salvando}><Plus size={16} strokeWidth={1.5} aria-hidden="true" />Adicionar demanda</button>
          </div>
        </form>
      </section>

      <div className="toolbar filtros-central">
        <label>Buscar demanda<input value={busca} placeholder="Título, nota ou praça" onChange={e => setBusca(e.target.value)} /></label>
        <label>Prioridade<select value={filtroPrio} onChange={e => setFiltroPrio(e.target.value)}>
          <option value="">Todas</option><option value="alta">Alta</option><option value="media">Média</option><option value="baixa">Baixa</option>
        </select></label>
      </div>

      {carregando ? <p role="status">Carregando quadro de demandas…</p> : (
        <section className="demandas-kanban" aria-label="Quadro de demandas">
          {Object.entries(statusDemanda).map(([chave, rotulo]) => {
            const lista = filtradas.filter(d => d.status === chave)
            const podeReceber = !salvando && arrastada && arrastada.status !== chave
            return (
              <section key={chave} className={'kanban-col demanda-col-' + chave + (alvo === chave ? ' recebendo' : '')}
                onDragOver={e => { if (podeReceber) { e.preventDefault(); setAlvo(chave) } }}
                onDragLeave={e => { if (!e.currentTarget.contains(e.relatedTarget)) setAlvo('') }}
                onDrop={e => {
                  if (!podeReceber) return
                  e.preventDefault()
                  mover(arrastada.id, chave)
                  setArrastada(null); setAlvo('')
                }}>
                <header className="kanban-col-header"><h2>{rotulo}</h2><small>{lista.length}</small></header>
                <div className="kanban-col-body">
                  {!lista.length && <p className="sem-registro">Nenhuma demanda aqui.</p>}
                  {lista.map(item => {
                    const colab = equipe.find(c => c.id === item.colaborador_id)?.nome
                    const vencida = item.prazo && item.status !== 'concluido' && item.prazo < hoje()
                    return (
                      <article key={item.id} className="kanban-card demanda-card" draggable={!salvando}
                        onDragStart={() => setArrastada({ id: item.id, status: item.status })}
                        onDragEnd={() => { setArrastada(null); setAlvo('') }}>
                        <div className="kanban-card-topo">
                          <Badge valor={prioridadesDemanda[item.prioridade]} />
                          <div className="toolbar toolbar-compacto">
                            {item.status !== 'concluido' && (
                              <button type="button" className="demanda-icon-btn" title="Concluir" aria-label={'Concluir demanda ' + item.titulo} disabled={salvando} onClick={() => mover(item.id, 'concluido')}>
                                <CheckCircle2 size={16} strokeWidth={1.5} aria-hidden="true" />
                              </button>
                            )}
                            <button type="button" className="demanda-icon-btn perigo" title="Excluir" aria-label={'Excluir demanda ' + item.titulo} disabled={salvando} onClick={() => setDemandaExcluir(item)}>
                              <Trash2 size={16} strokeWidth={1.5} aria-hidden="true" />
                            </button>
                          </div>
                        </div>
                        <h3 className="demanda-titulo">{item.titulo}</h3>
                        {item.descricao && <p className="demanda-desc">{item.descricao}</p>}
                        <div className="kanban-tags">
                          {item.prazo && (
                            <span className={'kanban-tag' + (vencida ? ' kanban-tag-prazo prazo-vencido' : '')}>
                              <Calendar size={12} aria-hidden="true" /> {dataBR(item.prazo)}
                            </span>
                          )}
                          {item.praca && <span className="kanban-tag">{item.praca}</span>}
                          {colab && <span className="kanban-tag"><User size={12} aria-hidden="true" /> {colab}</span>}
                        </div>
                        <div className="demanda-mover-acoes">
                          {chave !== 'a_fazer' && <button type="button" disabled={salvando} onClick={() => mover(item.id, 'a_fazer')}>A fazer</button>}
                          {chave !== 'em_andamento' && <button type="button" disabled={salvando} onClick={() => mover(item.id, 'em_andamento')}>Em andamento</button>}
                          {chave !== 'concluido' && <button type="button" disabled={salvando} onClick={() => mover(item.id, 'concluido')}>Concluir</button>}
                        </div>
                      </article>
                    )
                  })}
                </div>
              </section>
            )
          })}
        </section>
      )}
      <DialogoConfirmacao
        aberto={!!demandaExcluir}
        titulo="Remover demanda"
        descricao={demandaExcluir ? 'Remover "' + demandaExcluir.titulo + '" permanentemente?' : ''}
        textoConfirmar="Remover demanda"
        perigo
        ocupado={salvando}
        onCancelar={() => setDemandaExcluir(null)}
        onConfirmar={confirmarExclusaoDemanda}
      />
    </div>
  )
}
