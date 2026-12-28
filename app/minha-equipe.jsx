'use client'

import { useEffect, useState } from 'react'
import { Crown, Users } from 'lucide-react'
import { normalize } from './operacao.mjs'
import { tendenciaSemanal, rotuloSemanaBase } from './indicadores.mjs'

const etapas = { novo: 'Novos casos', em_contato: 'Em contato', aguardando: 'Aguardando retorno', recuperado: 'Recuperados', encerrado: 'Encerrados' }
const camposCaso = 'id,entregador_id,praca,semana_entrada,ultima_semana,motivo,prioridade,prioridade_atual,responsavel_id,aberto,etapa,proximo_contato,nome_entregador:dados_origem->>NomeDriver,destaque:dados_origem->>Destaque'
const limite = 20
const dataBR = v => v ? String(v).slice(0, 10).split('-').reverse().join('/') : '—'

function Badge({ valor }) {
  const chave = normalize(valor).replace(/[^a-z0-9]+/g, '-')
  return <span className={'badge badge-' + chave}>{{ media: 'Média', reativacao: 'Reativação' }[chave] || valor || '—'}</span>
}

export function MinhaEquipe({ db, usuario, versao, abrir }) {
  const [info, setInfo] = useState(null)
  const [carregandoInfo, setCarregandoInfo] = useState(true)
  const [erro, setErro] = useState('')
  const [membroFiltro, setMembroFiltro] = useState('')
  const [etapaFiltro, setEtapaFiltro] = useState('')
  const [prioridadeFiltro, setPrioridadeFiltro] = useState('')
  const [pracaFiltro, setPracaFiltro] = useState('')
  const [busca, setBusca] = useState('')
  const [soAbertos, setSoAbertos] = useState(true)
  const [pagina, setPagina] = useState(0)
  const [casos, setCasos] = useState([])
  const [total, setTotal] = useState(0)
  const [carregandoCasos, setCarregandoCasos] = useState(false)

  useEffect(() => {
    let ativo = true
    setCarregandoInfo(true)
    setErro('')
    db.rpc('dados_minha_equipe')
      .then(({ data, error }) => {
        if (!ativo) return
        if (error) {
          if (error.code === 'PGRST202') {
            setErro('Execute o arquivo Ativar-RBAC-e-Equipes.sql no SQL Editor do Supabase para liberar a aba Minha equipe.')
          } else {
            setErro(error.message)
          }
        } else {
          setInfo(data)
        }
      })
      .catch(() => { if (ativo) setErro('Não foi possível carregar os dados da sua equipe.') })
      .finally(() => { if (ativo) setCarregandoInfo(false) })
    return () => { ativo = false }
  }, [db, versao])

  useEffect(() => {
    const membrosIds = (info?.membros || []).map(m => m.id)
    if (!info?.equipe || !membrosIds.length) {
      setCasos([])
      setTotal(0)
      return
    }
    let ativo = true
    setCarregandoCasos(true)
    let q = db
      .from('casos')
      .select(camposCaso + ',evolucao_semanal(semana,prioridade,indicadores)', { count: 'exact' })
      .order('semana', { referencedTable: 'evolucao_semanal', ascending: false })
      .limit(2, { referencedTable: 'evolucao_semanal' })
      .order('ultima_semana', { ascending: false, nullsFirst: false })
      .order('id')

    if (membroFiltro) q = q.eq('responsavel_id', membroFiltro)
    else q = q.in('responsavel_id', membrosIds)

    if (soAbertos) q = q.eq('aberto', true)
    if (etapaFiltro) q = q.eq('etapa', etapaFiltro)
    if (prioridadeFiltro) {
      const vars = prioridadeFiltro === 'Média' ? ['Média', 'Media'] : prioridadeFiltro === 'Reativação' ? ['Reativação', 'Reativacao'] : [prioridadeFiltro]
      q = q.in('prioridade_atual', vars)
    }
    if (pracaFiltro.trim()) q = q.ilike('praca', '%' + pracaFiltro.trim() + '%')
    const trecho = busca.trim().replace(/[^\p{L}\p{N} ._-]/gu, '').trim()
    if (trecho) {
      q = q.or('id.ilike.%' + trecho + '%,entregador_id.ilike.%' + trecho + '%,motivo.ilike.%' + trecho + '%,dados_origem->>NomeDriver.ilike.%' + trecho + '%')
    }

    q.range(pagina * limite, (pagina + 1) * limite - 1)
      .then(({ data, count, error }) => {
        if (!ativo) return
        if (error) { setErro(error.message); setCasos([]); setTotal(0) }
        else { setCasos(data || []); setTotal(count || 0) }
      })
      .finally(() => { if (ativo) setCarregandoCasos(false) })
    return () => { ativo = false }
  }, [db, info, membroFiltro, etapaFiltro, prioridadeFiltro, pracaFiltro, busca, soAbertos, pagina, versao])

  if (erro) return <section className="panel"><p className="erro" role="alert">{erro}</p></section>
  if (carregandoInfo) return <section className="panel"><p role="status">Carregando sua equipe…</p></section>
  if (!info?.equipe) {
    return (
      <section className="panel">
        <h2>Minha equipe</h2>
        <p>Você ainda não está vinculado a nenhuma equipe. Peça ao Administrador Geral para adicionar você no painel de <b>Administração</b>.</p>
      </section>
    )
  }

  const membros = info.membros || []
  const mapaNomes = new Map(membros.map(m => [m.id, m.nome]))
  const totalAtivosEquipe = membros.reduce((s, m) => s + Number(m.ativos_total || 0), 0)

  return (
    <section className="admin-workspace">
      <section className="panel">
        <div className="admin-topo">
          <div>
            <h2><Users size={18} strokeWidth={1.5} aria-hidden="true" style={{ verticalAlign: 'text-bottom', marginRight: 6 }} />{info.equipe.nome}</h2>
            <p className="admin-sub">
              {info.equipe.descricao ? info.equipe.descricao + ' · ' : ''}
              Líder: <b>{info.equipe.lider_nome || 'Não definido'}</b> · {membros.length} membro(s) · {totalAtivosEquipe.toLocaleString('pt-BR')} casos abertos na equipe
            </p>
          </div>
          {membroFiltro && <button type="button" onClick={() => { setMembroFiltro(''); setPagina(0) }}>Ver toda a equipe</button>}
        </div>

        <div className="equipe-membros-grid">
          {membros.map(m => {
            const ativo = membroFiltro === m.id
            return (
              <button
                type="button"
                key={m.id}
                className={'equipe-membro-card' + (ativo ? ' selecionado' : '')}
                aria-pressed={ativo}
                onClick={() => { setMembroFiltro(ativo ? '' : m.id); setPagina(0) }}
              >
                <div className="equipe-membro-topo">
                  <b>{m.nome}{m.id === usuario ? ' (você)' : ''}</b>
                  {m.e_lider && <span className="badge badge-media"><Crown size={11} strokeWidth={1.75} aria-hidden="true" /> Líder</span>}
                </div>
                <small className="texto-suave">{m.cargo_nome}</small>
                <div className="equipe-membro-nums">
                  <span><b>{Number(m.ativos_total || 0).toLocaleString('pt-BR')}</b> ativos</span>
                  <span><b>{Number(m.retornos_pendentes || 0).toLocaleString('pt-BR')}</b> retornos</span>
                </div>
              </button>
            )
          })}
        </div>
      </section>

      <section className="panel">
        <div className="admin-topo">
          <div>
            <h3>Casos da equipe{membroFiltro ? ' · ' + (mapaNomes.get(membroFiltro) || '') : ''}</h3>
            <p className="admin-sub">Você pode abrir e consultar o histórico de qualquer colega. Somente o responsável, o líder ou a supervisão alteram o atendimento.</p>
          </div>
        </div>

        <div className="toolbar filtros-central" style={{ marginBottom: 12 }}>
          <label>Buscar<input value={busca} placeholder="Caso, nome, UUID ou motivo" onChange={e => { setBusca(e.target.value); setPagina(0) }} /></label>
          <label>Membro<select value={membroFiltro} onChange={e => { setMembroFiltro(e.target.value); setPagina(0) }}>
            <option value="">Todos da equipe</option>
            {membros.map(m => <option key={m.id} value={m.id}>{m.nome}{m.e_lider ? ' (Líder)' : ''}</option>)}
          </select></label>
          <label>Etapa<select value={etapaFiltro} onChange={e => { setEtapaFiltro(e.target.value); setPagina(0) }}>
            <option value="">Todas</option>
            {Object.entries(etapas).map(([id, rot]) => <option key={id} value={id}>{rot}</option>)}
          </select></label>
          <label>Prioridade<select value={prioridadeFiltro} onChange={e => { setPrioridadeFiltro(e.target.value); setPagina(0) }}>
            <option value="">Todas</option>
            {['Alta', 'Média', 'Reativação', 'Monitoramento'].map(p => <option key={p}>{p}</option>)}
          </select></label>
          <label>Praça<input value={pracaFiltro} placeholder="Todas" onChange={e => { setPracaFiltro(e.target.value); setPagina(0) }} /></label>
          <label className="filtro-novos" style={{ alignSelf: 'center', marginTop: 18 }}>
            <input type="checkbox" checked={soAbertos} onChange={e => { setSoAbertos(e.target.checked); setPagina(0) }} />
            Apenas abertos
          </label>
          <button type="button" onClick={() => { setBusca(''); setMembroFiltro(''); setEtapaFiltro(''); setPrioridadeFiltro(''); setPracaFiltro(''); setSoAbertos(true); setPagina(0) }}>Limpar filtros</button>
        </div>

        {carregandoCasos && !casos.length ? (
          <p role="status">Carregando casos da equipe…</p>
        ) : !casos.length ? (
          <p className="sem-registro">Nenhum caso encontrado para este filtro.</p>
        ) : (
          <div className="table">
            <table>
              <thead>
                <tr>
                  <th scope="col">Caso / entregador</th>
                  <th scope="col">Responsável</th>
                  <th scope="col">Praça</th>
                  <th scope="col">Motivo</th>
                  <th scope="col">Prioridade</th>
                  <th scope="col">Etapa</th>
                  <th scope="col">Retorno</th>
                  <th scope="col">Última semana</th>
                </tr>
              </thead>
              <tbody>
                {casos.map(item => {
                  const tend = tendenciaSemanal(item.evolucao_semanal)
                  const eMeu = item.responsavel_id === usuario
                  return (
                    <tr key={item.id} className="caso-linha" onClick={() => abrir(item)}>
                      <th scope="row">
                        <button type="button" className="caso-link" onClick={e => { e.stopPropagation(); abrir(item) }}>
                          {item.id.slice(0, 12)}
                        </button>
                        {item.nome_entregador && <small className="block">{item.nome_entregador}</small>}
                        {tend && <span className={'badge badge-tendencia-' + tend}>{tend === 'melhora' ? 'Melhora' : 'Piora'}</span>}
                      </th>
                      <td>{mapaNomes.get(item.responsavel_id) || '—'}{eMeu && <small className="block">Você</small>}</td>
                      <td>{item.praca}</td>
                      <td>{item.motivo}</td>
                      <td><Badge valor={item.prioridade_atual || item.prioridade} /></td>
                      <td><Badge valor={etapas[item.etapa]} /></td>
                      <td>{dataBR(item.proximo_contato)}</td>
                      <td>{rotuloSemanaBase(item.ultima_semana)}</td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        )}

        <div className="toolbar paginacao-central">
          <small>{Number(total).toLocaleString('pt-BR')} casos · página {pagina + 1} de {Math.max(1, Math.ceil(total / limite))}</small>
          <button type="button" disabled={pagina === 0 || carregandoCasos} onClick={() => setPagina(p => p - 1)}>Anterior</button>
          <button type="button" disabled={(pagina + 1) * limite >= total || carregandoCasos} onClick={() => setPagina(p => p + 1)}>Próxima</button>
        </div>
      </section>
    </section>
  )
}
