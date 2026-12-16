'use client'

import { useEffect, useRef, useState } from 'react'
import { Calendar, CheckCircle2, Star, User } from 'lucide-react'
import { hoje, normalize, topicosRelatados } from './operacao.mjs'
import { indicador } from './indicadores.mjs'

const etapasCadastro = {
  novo: 'Novos cadastros',
  em_contato: 'Em contato',
  aguardando: 'Aguardando retorno',
  ativado: 'Ativados',
  encerrado: 'Encerrados',
}
const etapasAbertas = ['novo', 'em_contato', 'aguardando']
const resultadosCadastro = [
  'Boas-vindas enviadas',
  'Respondeu',
  'Sem resposta',
  'Número inválido',
  'Solicitou retorno',
  'Iniciou operação',
  'Dúvida no app/cadastro',
  'Desistiu',
]
const selecaoCampos =
  'id,entregador_id,nome,praca,subpraca,celular,modal,data_cadastro,etapa,aberto,proximo_contato,ultimo_atendente_id,ultimo_atendente_nome,ultimo_atendimento_em,ultima_acao,criado_em,destaque:dados_origem->>Destaque,contrato:dados_origem->>CONTRATO'
const limiteLista = 20
const limiteKanban = 20

const emDestaque = item =>
  item?.destaque === 'true' ||
  item?.destaque === true ||
  item?.dados_origem?.Destaque === true ||
  item?.dados_origem?.Destaque === 'true'

function dataBR(valor) {
  return valor ? String(valor).slice(0, 10).split('-').reverse().join('/') : '—'
}

function dataHoraBR(valor) {
  return valor
    ? new Date(valor).toLocaleString('pt-BR', {
        timeZone: 'America/Sao_Paulo',
        dateStyle: 'short',
        timeStyle: 'short',
      })
    : '—'
}

function Badge({ valor }) {
  const chave = normalize(valor).replace(/[^a-z0-9]+/g, '-')
  return (
    <span className={'badge badge-' + chave}>
      {{ media: 'Média', reativacao: 'Reativação' }[chave] || valor || '—'}
    </span>
  )
}

function formatarProducaoData(valor) {
  if (!valor) return ''
  const texto = String(valor).trim()
  if (/^\d{4}-\d{2}-\d{2}/.test(texto)) return dataBR(texto)
  return texto
}

function dataAtras(dias) {
  const d = new Date(hoje() + 'T12:00:00Z')
  d.setUTCDate(d.getUTCDate() - dias)
  return d.toISOString().slice(0, 10)
}

function faixaCadastro(item, prod) {
  if (prod?.ja_rodou) {
    const ultimo = formatarProducaoData(prod.ultima_producao || prod.ultima_semana)
    return {
      codigo: 'rodando',
      rotulo: ultimo ? 'Rodando · ' + ultimo : 'Rodando',
      rotuloCurto: ultimo ? 'Rodando · ' + ultimo.slice(0, 10) : 'Rodando',
      classe: 'badge-ja-rodou',
    }
  }
  if (!item?.data_cadastro) {
    return { codigo: 'sem_data', rotulo: 'Ainda não rodou', rotuloCurto: 'Sem produção', classe: '' }
  }
  const dias = Math.max(0, Math.floor((Date.parse(hoje()) - Date.parse(String(item.data_cadastro).slice(0, 10))) / 86400000))
  if (dias >= 60) return { codigo: '60d', rotulo: '60d+ sem rodar', rotuloCurto: '60d+ sem rodar', classe: 'badge-alta' }
  if (dias >= 30) return { codigo: '30d', rotulo: '30d sem rodar', rotuloCurto: '30d sem rodar', classe: 'badge-alta' }
  if (dias >= 15) return { codigo: '15d', rotulo: '15d sem rodar', rotuloCurto: '15d sem rodar', classe: 'badge-media' }
  if (dias >= 7) return { codigo: '7d', rotulo: '7d sem rodar', rotuloCurto: '7d sem rodar', classe: 'badge-media' }
  return { codigo: 'recente', rotulo: '< 7d · Recém-chegado', rotuloCurto: '< 7d', classe: 'badge-novo' }
}

function ResumoProducao({ item, prod }) {
  const faixa = faixaCadastro(item, prod)
  return (
    <>
      <span className={'badge ' + faixa.classe} title={prod?.ultima_semana ? 'Última semana na base: ' + prod.ultima_semana : undefined}>
        {faixa.rotulo}
      </span>
      {prod?.ja_rodou && (
        <small className="block">
          {indicador(prod.pedidos, 'pedidos')} ped · {indicador(prod.horas_online, 'horas_online')} ({prod.ultima_semana})
        </small>
      )}
    </>
  )
}

export function NovosEntregadores({ db, versaoExterna }) {
  const [visao, setVisao] = useState('lista')
  const [busca, setBusca] = useState('')
  const [etapaFiltro, setEtapaFiltro] = useState('')
  const [faixaFiltro, setFaixaFiltro] = useState('')
  const [praca, setPraca] = useState('')
  const [atendenteFiltro, setAtendenteFiltro] = useState('')
  const [soSemAtendimento, setSoSemAtendimento] = useState(false)
  const [soDestaque, setSoDestaque] = useState(false)
  const [paginas, setPaginas] = useState({})
  const [colunas, setColunas] = useState([])
  const [producao, setProducao] = useState({})
  const [carregando, setCarregando] = useState(true)
  const [pendenteSql, setPendenteSql] = useState(false)
  const [ocupado, setOcupado] = useState(false)
  const [erro, setErro] = useState('')
  const [aviso, setAviso] = useState('')
  const [versao, reler] = useState(0)
  const [detalhe, setDetalhe] = useState(null)

  useEffect(() => {
    if (!aviso) return
    const timer = setTimeout(() => setAviso(''), 4000)
    return () => clearTimeout(timer)
  }, [aviso])

  function recorte() {
    setPaginas({})
    setErro('')
    setAviso('')
    setDetalhe(null)
  }

  useEffect(() => {
    let ativo = true
    setCarregando(true)
    setErro('')
    const chaves = visao === 'lista' ? ['lista'] : Object.keys(etapasCadastro)
    Promise.all(
      chaves.map(async etapa => {
        const pagina = paginas[etapa] || 0
        const limite = visao === 'kanban' ? limiteKanban : limiteLista
        let consulta = db.from('novos_entregadores').select(selecaoCampos, { count: 'exact' })
        if (etapa !== 'lista') consulta = consulta.eq('etapa', etapa)
        else if (etapaFiltro) consulta = consulta.eq('etapa', etapaFiltro)

        const trecho = busca.trim().replace(/[^\p{L}\p{N} ._-]/gu, '').trim()
        if (trecho) {
          consulta = consulta.or(
            'id.ilike.%' + trecho + '%,entregador_id.ilike.%' + trecho + '%,nome.ilike.%' + trecho + '%,celular.ilike.%' + trecho + '%'
          )
        }
        if (praca.trim()) consulta = consulta.ilike('praca', '%' + praca.trim() + '%')
        if (atendenteFiltro.trim()) consulta = consulta.ilike('ultimo_atendente_nome', '%' + atendenteFiltro.trim() + '%')
        if (soSemAtendimento) consulta = consulta.is('ultimo_atendente_id', null)
        if (soDestaque) consulta = consulta.eq('dados_origem->>Destaque', 'true')
        if (faixaFiltro === 'recente') consulta = consulta.gt('data_cadastro', dataAtras(7))
        else if (faixaFiltro === '7d') consulta = consulta.lte('data_cadastro', dataAtras(7)).gt('data_cadastro', dataAtras(15))
        else if (faixaFiltro === '15d') consulta = consulta.lte('data_cadastro', dataAtras(15)).gt('data_cadastro', dataAtras(30))
        else if (faixaFiltro === '30d') consulta = consulta.lte('data_cadastro', dataAtras(30)).gt('data_cadastro', dataAtras(60))
        else if (faixaFiltro === '60d') consulta = consulta.lte('data_cadastro', dataAtras(60))

        consulta = consulta
          .order('data_cadastro', { ascending: false, nullsFirst: false })
          .order('criado_em', { ascending: false })
          .order('id')

        const { data, count, error } = await consulta.range(pagina * limite, pagina * limite + limite - 1)
        if (error) throw error
        return { etapa, pagina, limite, total: count || 0, itens: data || [] }
      })
    )
      .then(async dados => {
        if (!ativo) return
        setPendenteSql(false)
        const ajustes = dados.filter(c => c.pagina > Math.max(0, Math.ceil(c.total / c.limite) - 1))
        if (ajustes.length) {
          setPaginas(valor => ({
            ...valor,
            ...Object.fromEntries(ajustes.map(c => [c.etapa, Math.max(0, Math.ceil(c.total / c.limite) - 1)])),
          }))
          return
        }
        setColunas(dados.map(c => ({ ...c, visao })))
        const ids = [...new Set(dados.flatMap(c => c.itens.map(i => i.entregador_id)).filter(Boolean))]
        if (!ids.length) {
          setProducao({})
          return
        }
        const { data: prodData } = await db.rpc('status_producao_novos_entregadores', { p_entregador_ids: ids })
        if (!ativo) return
        if (Array.isArray(prodData)) {
          setProducao(Object.fromEntries(prodData.map(r => [r.entregador_id, r])))
        }
      })
      .catch(e => {
        if (!ativo) return
        if (['PGRST205', '42P01', 'PGRST202', '42883'].includes(e?.code)) {
          setPendenteSql(true)
        } else {
          setErro(e.message || 'Não foi possível carregar os novos entregadores.')
        }
      })
      .finally(() => {
        if (ativo) setCarregando(false)
      })
    return () => {
      ativo = false
    }
  }, [db, visao, busca, etapaFiltro, faixaFiltro, praca, atendenteFiltro, soSemAtendimento, soDestaque, paginas, versao, versaoExterna])

  async function abrir(item) {
    if (ocupado) return
    setDetalhe({ item, carregando: true })
    setOcupado(true)
    setErro('')
    try {
      const [atualRes, histRes, evolRes] = await Promise.all([
        db.from('novos_entregadores').select('*').eq('id', item.id).maybeSingle(),
        db
          .from('novos_entregadores_historico')
          .select('id,autor_nome,tipo,canal,resultado,observacao,etapa_anterior,etapa_nova,retorno,criado_em')
          .eq('novo_entregador_id', item.id)
          .order('id', { ascending: false })
          .limit(200),
        db.rpc('evolucao_novo_entregador', { p_entregador_id: item.entregador_id }),
      ])
      if (atualRes.error) throw atualRes.error
      if (!atualRes.data) throw Error('Entregador não encontrado.')
      if (histRes.error) throw histRes.error
      setDetalhe(atual =>
        atual?.item.id === item.id
          ? {
              item: atualRes.data,
              historico: histRes.data || [],
              evolucao: evolRes.error ? [] : evolRes.data || [],
            }
          : atual
      )
    } catch (e) {
      setDetalhe(atual =>
        atual?.item.id === item.id ? { item, erro: e.message || 'Não foi possível carregar o entregador.' } : atual
      )
    } finally {
      setOcupado(false)
    }
  }

  async function executar(funcao, parametros, mensagem, manterAberto = false) {
    if (ocupado) return
    setOcupado(true)
    setErro('')
    setAviso('')
    try {
      const { error } = await db.rpc(funcao, parametros)
      if (error) throw error
      reler(v => v + 1)
      setAviso(mensagem)
      if (manterAberto && detalhe?.item?.id) {
        const idAtual = detalhe.item.id
        const eidAtual = detalhe.item.entregador_id
        const [atualRes, histRes, evolRes] = await Promise.all([
          db.from('novos_entregadores').select('*').eq('id', idAtual).maybeSingle(),
          db
            .from('novos_entregadores_historico')
            .select('id,autor_nome,tipo,canal,resultado,observacao,etapa_anterior,etapa_nova,retorno,criado_em')
            .eq('novo_entregador_id', idAtual)
            .order('id', { ascending: false })
            .limit(200),
          db.rpc('evolucao_novo_entregador', { p_entregador_id: eidAtual }),
        ])
        if (!atualRes.error && atualRes.data) {
          setDetalhe({
            item: atualRes.data,
            historico: histRes.data || [],
            evolucao: evolRes.error ? [] : evolRes.data || [],
          })
        }
      } else {
        setDetalhe(null)
      }
    } catch (e) {
      setErro(e.message || 'Não foi possível salvar a ação.')
    } finally {
      setOcupado(false)
    }
  }

  async function alternarDestaque(item) {
    const proximo = !emDestaque(item)
    await executar(
      'alternar_destaque_novo_entregador',
      { p_id: item.id, p_destaque: proximo },
      proximo ? 'Entregador colocado em destaque.' : 'Destaque removido.',
      true
    )
  }

  if (pendenteSql) {
    return (
      <section className="panel">
        <h2>Ativação de Novos Entregadores pendente</h2>
        <p>
          Execute o arquivo <code>Ativar-Novos-Entregadores.sql</code> no SQL Editor do Supabase para liberar a fila de
          novos entregadores do cadastro, o registro de último atendente e o cruzamento automático com o Power BI.
        </p>
        <button onClick={() => reler(v => v + 1)}>Verificar novamente</button>
      </section>
    )
  }

  const exibidas = colunas
    .filter(c => c.visao === visao)
    .map(c => {
      if (!faixaFiltro) return c
      const itensFiltrados = c.itens.filter(item => faixaCadastro(item, producao[item.entregador_id]).codigo === faixaFiltro)
      return { ...c, itens: itensFiltrados, total: faixaFiltro === 'rodando' ? itensFiltrados.length : c.total }
    })

  return (
    <>
      {erro && (
        <p className="erro" role="alert">
          {erro}
        </p>
      )}
      {aviso && (
        <p className="aviso" role="status">
          {aviso}
        </p>
      )}

      <section className="panel toolbar" aria-label="Filtros de novos entregadores">
        <label>
          Buscar nome, UUID, celular ou ID
          <input
            value={busca}
            onChange={e => {
              setBusca(e.target.value)
              recorte()
            }}
          />
        </label>
        <label>
          Etapa
          <select
            value={etapaFiltro}
            onChange={e => {
              setEtapaFiltro(e.target.value)
              recorte()
            }}
          >
            <option value="">Todas</option>
            {Object.entries(etapasCadastro).map(([id, nome]) => (
              <option key={id} value={id}>
                {nome}
              </option>
            ))}
          </select>
        </label>
        <label>
          Faixa / Status
          <select
            value={faixaFiltro}
            onChange={e => {
              setFaixaFiltro(e.target.value)
              recorte()
            }}
          >
            <option value="">Todas as faixas</option>
            <option value="rodando">Rodando</option>
            <option value="recente">&lt; 7d · Recém-chegado</option>
            <option value="7d">7d sem rodar</option>
            <option value="15d">15d sem rodar</option>
            <option value="30d">30d sem rodar</option>
            <option value="60d">60d+ sem rodar</option>
          </select>
        </label>
        <label>
          Praça
          <input
            value={praca}
            placeholder="Todas"
            onChange={e => {
              setPraca(e.target.value)
              recorte()
            }}
          />
        </label>
        <label>
          Último atendente
          <input
            value={atendenteFiltro}
            placeholder="Qualquer colaborador"
            onChange={e => {
              setAtendenteFiltro(e.target.value)
              recorte()
            }}
          />
        </label>
        <button
          onClick={() => {
            setBusca('')
            setEtapaFiltro('')
            setFaixaFiltro('')
            setPraca('')
            setAtendenteFiltro('')
            setSoSemAtendimento(false)
            setSoDestaque(false)
            recorte()
          }}
        >
          Limpar filtros
        </button>
      </section>

      <div className="toolbar filtros-rapidos">
        <label className="filtro-novos">
          <input
            type="checkbox"
            checked={soSemAtendimento}
            onChange={e => {
              setSoSemAtendimento(e.target.checked)
              recorte()
            }}
          />{' '}
          Sem atendimento ainda
        </label>
        <label className="filtro-novos filtro-destaque">
          <input
            type="checkbox"
            checked={soDestaque}
            onChange={e => {
              setSoDestaque(e.target.checked)
              recorte()
            }}
          />{' '}
          Apenas em destaque
        </label>
      </div>

      <div className="toolbar visualizacao" aria-label="Visualização de novos entregadores">
        {['lista', 'kanban'].map(v => (
          <button
            key={v}
            aria-pressed={visao === v}
            onClick={() => {
              setVisao(v)
              recorte()
            }}
          >
            {v === 'lista' ? 'Lista' : 'Kanban'}
          </button>
        ))}
      </div>

      {carregando && exibidas.length > 0 && (
        <span className="atualizacao-discreta" role="status">
          Atualizando dados…
        </span>
      )}

      {carregando && exibidas.length === 0 ? (
        <p role="status">Carregando novos entregadores…</p>
      ) : visao === 'lista' ? (
        <section className="panel">
          <h2>Novos entregadores do cadastro</h2>
          {exibidas.map(c => (
            <div className="table" key={c.etapa}>
              <table className="carteira-lista">
                <thead>
                  <tr>
                    {[
                      'Entregador / ID',
                      'Cadastro',
                      'Modal / contrato',
                      'Etapa',
                      'Produção (Power BI)',
                      'Último atendente',
                      'Retorno',
                      'Ação rápida',
                    ].map(t => (
                      <th scope="col" key={t}>
                        {t}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {c.itens.map(item => {
                    const destacado = emDestaque(item)
                    const prod = producao[item.entregador_id]
                    return (
                      <tr
                        key={item.id}
                        className={'caso-linha' + (destacado ? ' tendencia-linha-destaque' : '')}
                        onClick={() => abrir(item)}
                      >
                        <th scope="row">
                          <button
                            className="caso-link"
                            disabled={ocupado}
                            onClick={e => {
                              e.stopPropagation()
                              abrir(item)
                            }}
                          >
                            {item.nome || item.id.slice(0, 12)}
                          </button>
                          <small className="block">{item.entregador_id.slice(0, 18)}</small>
                          {destacado && <span className="badge badge-destaque">Destaque</span>}
                        </th>
                        <td>{dataBR(item.data_cadastro)}</td>
                        <td>
                          {item.modal || item.praca || '—'}
                          {item.contrato && <small className="block">{item.contrato}</small>}
                          {item.praca && item.modal && <small className="block">{item.praca}</small>}
                          {item.subpraca && <small className="block">{item.subpraca}</small>}
                        </td>
                        <td>
                          <Badge valor={etapasCadastro[item.etapa]} />
                        </td>
                        <td>
                          <ResumoProducao item={item} prod={prod} />
                        </td>
                        <td>
                          {item.ultimo_atendente_nome ? (
                            <>
                              <b>{item.ultimo_atendente_nome}</b>
                              <small className="block">
                                {item.ultima_acao || 'Verificado'} · {dataHoraBR(item.ultimo_atendimento_em)}
                              </small>
                            </>
                          ) : (
                            <small className="texto-suave">Sem atendimento</small>
                          )}
                        </td>
                        <td>{dataBR(item.proximo_contato)}</td>
                        <td>
                          <button
                            type="button"
                            className="btn-verificar-rapido"
                            disabled={ocupado}
                            onClick={e => {
                              e.stopPropagation()
                              executar(
                                'verificar_novo_entregador',
                                { p_id: item.id, p_observacao: null },
                                'Verificação registrada com seu nome.'
                              )
                            }}
                          >
                            <CheckCircle2 size={14} strokeWidth={1.5} aria-hidden="true" /> Verificar
                          </button>
                        </td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
              <Paginacao coluna={c} mudar={p => setPaginas({ lista: p })} />
            </div>
          ))}
        </section>
      ) : (
        <KanbanCadastro
          colunas={exibidas}
          producao={producao}
          ocupado={ocupado || carregando}
          abrir={abrir}
          mover={(id, etapa) =>
            executar('mover_novo_entregador', { p_id: id, p_etapa: etapa }, 'Etapa atualizada com seu nome.')
          }
          mudarPagina={(etapa, pagina) => setPaginas(anterior => ({ ...anterior, [etapa]: pagina }))}
        />
      )}

      {detalhe && (
        <PainelNovoEntregador fechar={() => setDetalhe(null)}>
          {erro && (
            <p className="erro" role="alert">
              {erro}
            </p>
          )}
          {detalhe.carregando || detalhe.erro ? (
            <section className="panel" aria-busy={!!detalhe.carregando}>
              <h2>{detalhe.item.nome || detalhe.item.id}</h2>
              {detalhe.carregando ? (
                <p role="status">Carregando dados, produção e histórico…</p>
              ) : (
                <>
                  <p role="alert">{detalhe.erro}</p>
                  <button onClick={() => abrir(detalhe.item)}>Tentar novamente</button>
                </>
              )}
            </section>
          ) : (
            <DetalheNovoEntregador
              {...detalhe}
              ocupado={ocupado}
              alternarDestaque={alternarDestaque}
              verificar={obs =>
                executar(
                  'verificar_novo_entregador',
                  { p_id: detalhe.item.id, p_observacao: obs || null },
                  'Verificação registrada com seu nome.',
                  true
                )
              }
              registrar={params =>
                executar(
                  'registrar_contato_novo_entregador',
                  params,
                  'Atendimento registrado e último atendente atualizado.',
                  true
                )
              }
            />
          )}
        </PainelNovoEntregador>
      )}
    </>
  )
}

function KanbanCadastro({ colunas, producao, ocupado, abrir, mover, mudarPagina }) {
  const [arrastado, setArrastado] = useState(null)
  const [alvo, setAlvo] = useState('')
  function limpar() {
    setArrastado(null)
    setAlvo('')
  }
  return (
    <section aria-label="Novos entregadores em Kanban" className="kanban">
      {colunas.map(c => {
        const podeReceber = !ocupado && arrastado && etapasAbertas.includes(c.etapa) && arrastado.etapa !== c.etapa
        return (
          <section
            key={c.etapa}
            className={'kanban-col coluna-' + c.etapa + (alvo === c.etapa ? ' recebendo' : '')}
            onDragOver={e => {
              if (podeReceber) {
                e.preventDefault()
                e.dataTransfer.dropEffect = 'move'
                setAlvo(c.etapa)
              }
            }}
            onDragLeave={e => {
              if (!e.currentTarget.contains(e.relatedTarget)) setAlvo('')
            }}
            onDrop={e => {
              if (!podeReceber) return
              e.preventDefault()
              mover(arrastado.id, c.etapa)
              limpar()
            }}
          >
            <header className="kanban-col-header">
              <h2>{etapasCadastro[c.etapa]}</h2>
              <small>{c.total}</small>
            </header>
            <div className="kanban-col-body">
              {c.itens.map(item => {
                const destacado = emDestaque(item)
                const prod = producao[item.entregador_id]
                const atendente = item.ultimo_atendente_nome || 'Sem atendimento'
                const semAtendente = !item.ultimo_atendente_nome
                const prazoSituacao = item.proximo_contato
                  ? item.proximo_contato < hoje()
                    ? 'vencido'
                    : item.proximo_contato === hoje()
                      ? 'hoje'
                      : 'agendado'
                  : ''
                return (
                  <article
                    key={item.id}
                    className="kanban-card"
                    data-arrastando={arrastado?.id === item.id}
                    draggable={!ocupado}
                    onClick={() => {
                      if (!ocupado) abrir(item)
                    }}
                    onDragStart={e => {
                      e.dataTransfer.effectAllowed = 'move'
                      e.dataTransfer.setData('text/plain', item.id)
                      setArrastado({ id: item.id, etapa: item.etapa })
                    }}
                    onDragEnd={limpar}
                  >
                    <div className="kanban-card-topo">
                      <button
                        type="button"
                        className="kanban-abrir kanban-caso-id"
                        disabled={ocupado}
                        onClick={e => {
                          e.stopPropagation()
                          abrir(item)
                        }}
                      >
                        {item.id.slice(0, 12)}
                      </button>
                      <div className="kanban-card-flags">
                        {destacado && <span className="badge badge-destaque">Destaque</span>}
                        {(() => {
                          const faixa = faixaCadastro(item, prod)
                          return <span className={'badge ' + faixa.classe}>{faixa.rotuloCurto}</span>
                        })()}
                      </div>
                    </div>
                    <h3 className="kanban-card-titulo" title={item.nome || item.entregador_id}>
                      {item.nome || item.entregador_id}
                    </h3>
                    <p className="kanban-motivo" title={[item.modal, item.contrato, item.praca].filter(Boolean).join(' · ')}>
                      {[item.modal, item.contrato, item.praca].filter(Boolean).join(' · ') || 'Cadastro'}
                    </p>
                    <div className="kanban-tags">
                      {item.data_cadastro && (
                        <span className="kanban-tag" title="Data de cadastro">
                          Cad. {dataBR(item.data_cadastro).slice(0, 5)}
                        </span>
                      )}
                      {prod?.ja_rodou && (
                        <span className="kanban-tag" title="Produção Power BI">
                          {indicador(prod.pedidos, 'pedidos')} ped · {prod.ultima_semana.replace(/^\d{4}-/, '')}
                        </span>
                      )}
                      {item.proximo_contato && (
                        <span className={'kanban-tag kanban-tag-prazo prazo-' + prazoSituacao} title="Próximo contato">
                          <Calendar size={12} aria-hidden="true" />
                          {dataBR(item.proximo_contato).slice(0, 5)}
                        </span>
                      )}
                    </div>
                    <footer className="kanban-rodape">
                      <span className={'kanban-dono' + (semAtendente ? ' sem-dono' : '')} title={'Último atendente: ' + atendente}>
                        <User size={12} aria-hidden="true" />
                        <span>{atendente}</span>
                      </span>
                      {item.ultimo_atendimento_em && (
                        <small className="kanban-entrada">
                          {new Date(item.ultimo_atendimento_em).toLocaleDateString('pt-BR', {
                            timeZone: 'America/Sao_Paulo',
                            day: '2-digit',
                            month: '2-digit',
                          })}
                        </small>
                      )}
                    </footer>
                  </article>
                )
              })}
              <Paginacao coluna={c} mudar={p => mudarPagina(c.etapa, p)} />
            </div>
          </section>
        )
      })}
    </section>
  )
}

function Paginacao({ coluna, mudar }) {
  if (!coluna.total) return <p>Nenhum entregador encontrado.</p>
  const limite = coluna.limite
  if (coluna.total <= limite) return null
  return (
    <div className="toolbar">
      <button disabled={!coluna.pagina} onClick={() => mudar(coluna.pagina - 1)}>
        Anterior
      </button>
      <small>
        {coluna.pagina + 1} de {Math.ceil(coluna.total / limite)}
      </small>
      <button disabled={(coluna.pagina + 1) * limite >= coluna.total} onClick={() => mudar(coluna.pagina + 1)}>
        Próxima
      </button>
    </div>
  )
}

function PainelNovoEntregador({ fechar, children }) {
  const ref = useRef(null)
  useEffect(() => {
    const dialog = ref.current
    dialog.showModal()
    return () => dialog.close()
  }, [])
  return (
    <dialog
      ref={ref}
      className="painel-caso"
      aria-labelledby="painel-novo-entregador-titulo"
      onCancel={e => {
        e.preventDefault()
        fechar()
      }}
      onClick={e => {
        if (e.target === e.currentTarget) fechar()
      }}
    >
      <div className="painel-caso-conteudo">
        <header>
          <h2 id="painel-novo-entregador-titulo">Acompanhamento de novo entregador</h2>
          <div className="toolbar">
            <button onClick={fechar} aria-label="Fechar acompanhamento">
              Fechar
            </button>
          </div>
        </header>
        {children}
      </div>
    </dialog>
  )
}

function DetalheNovoEntregador({ item, historico, evolucao, ocupado, alternarDestaque, verificar, registrar }) {
  const [acao, setAcao] = useState('manter')
  const [copiaNumero, setCopiaNumero] = useState('')
  const [notaVerificacao, setNotaVerificacao] = useState('')
  const destacado = emDestaque(item)
  const ultima = evolucao[0]
  const jaRodou = evolucao.some(e => Number(String(e.horas_online || '').replace(',', '.')) > 0 || Number(e.pedidos || 0) > 0)
  const origem = item.dados_origem || {}
  const campoOrigem = (...chaves) => {
    for (const k of chaves) {
      if (origem[k]) return origem[k]
      const achado = Object.entries(origem).find(([ok]) => ok.toLowerCase() === k.toLowerCase())?.[1]
      if (achado) return achado
    }
    return ''
  }
  const bruto = String(item.celular || campoOrigem('CONTATO', 'Celular', 'Telefone') || '').replace(/[^0-9]/g, '')
  const telefone = /^[0-9]{10,11}$/.test(bruto) ? '55' + bruto : /^55[0-9]{10,11}$/.test(bruto) ? bruto : ''

  async function copiarNumero() {
    try {
      await navigator.clipboard.writeText('+' + telefone)
      setCopiaNumero('Número copiado.')
    } catch {
      setCopiaNumero('Copie manualmente: +' + telefone)
    }
  }

  return (
    <section className="panel">
      <div className="caso-diagnostico">
        <div className="diagnostico-topo">
          <small>
            {item.id} · Cadastro {dataBR(item.data_cadastro)}
          </small>
          <button
            type="button"
            className={'btn-destaque' + (destacado ? ' ativo' : '')}
            disabled={ocupado}
            onClick={() => alternarDestaque(item)}
          >
            <Star size={14} fill={destacado ? 'currentColor' : 'none'} aria-hidden="true" />
            {destacado ? 'Em destaque' : 'Destacar entregador'}
          </button>
        </div>
        <h2>{item.nome || item.entregador_id}</h2>
        <div className="toolbar">
          <Badge valor={etapasCadastro[item.etapa]} />
          {destacado && <span className="badge badge-destaque">Em destaque</span>}
          {(() => {
            const prodDetalhe = jaRodou ? { ja_rodou: true, ultima_semana: ultima?.semana, ultima_producao: ultima?.semana } : null
            const faixa = faixaCadastro(item, prodDetalhe)
            return <span className={'badge ' + faixa.classe}>{faixa.rotulo}</span>
          })()}
        </div>
        <p className="ultimo-atendente-banner">
          {item.ultimo_atendente_nome ? (
            <>
              Último atendente: <b>{item.ultimo_atendente_nome}</b> · {item.ultima_acao || 'Verificado'} em{' '}
              {dataHoraBR(item.ultimo_atendimento_em)}
            </>
          ) : (
            'Nenhum colaborador verificou ou chamou este entregador ainda.'
          )}
        </p>
      </div>

      <article className="bloco-verificacao">
        <h3>Marcar como verificado</h3>
        <p>
          <small>
            Ao verificar, seu nome fica registrado como último atendente e entra no fluxo de histórico deste entregador.
          </small>
        </p>
        <div className="toolbar">
          <input
            value={notaVerificacao}
            maxLength={1000}
            placeholder="Nota rápida opcional (ex.: conferi documentos / cadastro ativo)"
            onChange={e => setNotaVerificacao(e.target.value)}
            style={{ flex: '1 1 260px' }}
          />
          <button
            type="button"
            className="primary"
            disabled={ocupado}
            onClick={() => {
              verificar(notaVerificacao)
              setNotaVerificacao('')
            }}
          >
            Marcar como verificado
          </button>
        </div>
      </article>

      <h3>Identificação e cadastro</h3>
      <dl className="dados-driver">
        {[
          ['Entregador', item.nome],
          ['UUID', item.entregador_id],
          ['Contato', item.celular || campoOrigem('CONTATO')],
          ['E-mail', campoOrigem('EMAIL', 'E-mail')],
          ['CPF', campoOrigem('CPF')],
          ['CNPJ', campoOrigem('CNPJ')],
          ['Modal', item.modal || campoOrigem('MODAL')],
          ['Contrato', campoOrigem('CONTRATO')],
          ...(item.praca ? [['Praça', item.praca]] : []),
          ...(item.subpraca ? [['Subpraça', item.subpraca]] : []),
          ['Data de cadastro', dataBR(item.data_cadastro)],
          ['Próximo contato', dataBR(item.proximo_contato)],
          ['Último atendente', item.ultimo_atendente_nome || 'Sem atendimento'],
        ].map(([rotulo, valor]) => (
          <div key={rotulo}>
            <dt>{rotulo}</dt>
            <dd>{valor || '—'}</dd>
          </div>
        ))}
      </dl>

      <article>
        <h3>Abordagem sugerida de boas-vindas</h3>
        <p>
          Olá{item.nome ? ', ' + item.nome.split(' ')[0] : ''}! Vi que seu cadastro foi aprovado recentemente. Conseguiu
          acessar o aplicativo certinho? Precisa de alguma ajuda para fazer suas primeiras entregas?
        </p>
        {telefone ? (
          <>
            <div className="toolbar">
              <a className="whatsapp" href={'https://wa.me/' + telefone} target="_blank" rel="noreferrer">
                Abrir WhatsApp
              </a>
              <a className="telegram" href={'https://t.me/+' + telefone} target="_blank" rel="noreferrer">
                Abrir Telegram
              </a>
              <button type="button" onClick={copiarNumero}>
                Copiar número
              </button>
            </div>
            <small className="block" role="status">
              {copiaNumero}
            </small>
          </>
        ) : (
          <small>Celular não informado no cadastro.</small>
        )}
      </article>

      <h3>Produção na base (Power BI)</h3>
      {ultima ? (
        <>
          <p>
            Última semana encontrada: <b>{ultima.semana}</b> · {ultima.motivo || 'Sem sinalização'} ·{' '}
            <Badge valor={ultima.prioridade} />
          </p>
          <div className="cards">
            {[
              ['Horas online', 'horas_online'],
              ['Pedidos', 'pedidos'],
              ['Ofertas', 'ofertas'],
              ['Rejeição', 'rejeicao_pct'],
            ].map(([nome, tipo]) => (
              <article key={tipo}>
                <small>{nome}</small>
                <strong>{indicador(ultima[tipo], tipo)}</strong>
              </article>
            ))}
          </div>
          <div className="table">
            <table>
              <thead>
                <tr>
                  <th>Semana</th>
                  <th>Prioridade</th>
                  <th>Horas online</th>
                  <th>Pedidos</th>
                  <th>Ofertas</th>
                  <th>Rejeição (%)</th>
                </tr>
              </thead>
              <tbody>
                {evolucao.map(e => (
                  <tr key={e.semana}>
                    <td>{e.semana}</td>
                    <td>
                      <Badge valor={e.prioridade} />
                    </td>
                    <td>{indicador(e.horas_online, 'horas_online')}</td>
                    <td>{indicador(e.pedidos, 'pedidos')}</td>
                    <td>{indicador(e.ofertas, 'ofertas')}</td>
                    <td>{indicador(e.rejeicao_pct, 'rejeicao_pct')}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      ) : (
        <p>Este entregador ainda não apareceu nas importações semanais do Power BI.</p>
      )}

      <h3>Fluxo de histórico ({historico.length})</h3>
      {historico.length ? (
        <div className="historico-fluxo">
          {historico.map(h => (
            <p key={h.id} className="historico-item">
              <span className={'badge badge-hist-' + h.tipo}>
                {h.tipo === 'verificacao' ? 'Verificação' : h.tipo === 'etapa' ? 'Etapa' : 'Atendimento'}
              </span>{' '}
              <b>{h.autor_nome}</b> · <b>{h.resultado}</b>
              {h.canal ? ' · ' + h.canal : ''} · {dataHoraBR(h.criado_em)}
              {h.retorno ? ' · Retorno ' + dataBR(h.retorno) : ''}
              {h.observacao && (
                <>
                  <br />
                  {h.observacao}
                </>
              )}
            </p>
          ))}
        </div>
      ) : (
        <p>Nenhuma verificação ou contato registrado ainda.</p>
      )}

      <form
        key={item.id + '-' + item.etapa}
        onSubmit={e => {
          e.preventDefault()
          const d = Object.fromEntries(new FormData(e.currentTarget))
          registrar({
            p_id: item.id,
            p_canal: d.canal,
            p_resultado: d.resultado,
            p_observacao: d.obs,
            p_acao: acao,
            p_data: d.data || null,
            p_etapa: d.etapa,
            p_topico: d.topico || null,
          })
        }}
      >
        <h3>{item.aberto ? 'Registrar atendimento' : 'Reabrir acompanhamento e registrar atendimento'}</h3>
        {!item.aberto && (
          <p>
            <small>
              Este entregador está em <b>{etapasCadastro[item.etapa]}</b>. Para reabrir, selecione uma etapa aberta e salve.
            </small>
          </p>
        )}
        <div className="toolbar">
          <label>
            Canal
            <select name="canal" defaultValue={historico.find(h => h.canal)?.canal || 'WhatsApp'}>
              <option>WhatsApp</option>
              <option>Telegram</option>
              <option>Ligação</option>
              <option>Outro</option>
            </select>
          </label>
          <label>
            Resultado
            <select name="resultado" defaultValue={resultadosCadastro[0]}>
              {resultadosCadastro.map(r => (
                <option key={r}>{r}</option>
              ))}
            </select>
          </label>
          <label>
            Tópico relatado
            <select name="topico" defaultValue="">
              <option value="">Detectar automaticamente</option>
              {topicosRelatados.map(t => (
                <option key={t}>{t}</option>
              ))}
            </select>
          </label>
          <label>
            Etapa
            <select name="etapa" defaultValue={!item.aberto || item.etapa === 'novo' ? 'em_contato' : item.etapa}>
              {Object.entries(etapasCadastro).map(([id, nome]) => (
                <option key={id} value={id}>
                  {nome}
                </option>
              ))}
            </select>
          </label>
          <label>
            Retorno
            <select value={acao} onChange={e => setAcao(e.target.value)}>
              <option value="manter">Manter</option>
              <option value="agendar">Agendar ou reagendar</option>
              <option value="concluir">Concluir</option>
            </select>
          </label>
          {acao === 'agendar' && (
            <label>
              Data
              <input name="data" type="date" required />
            </label>
          )}
        </div>
        <label>
          Observação
          <textarea name="obs" maxLength={3000} />
        </label>
        <button className="primary" disabled={ocupado}>
          {item.aberto ? 'Salvar atendimento' : 'Salvar e atualizar etapa'}
        </button>
      </form>
    </section>
  )
}
