'use client'

import { useEffect, useMemo, useState } from 'react'
import { Check, Crown, Edit3, Plus, Shield, Trash2, Users } from 'lucide-react'
import { normalize, traduzirErro } from './operacao.mjs'
import { DialogoConfirmacao } from './confirmacao'

const escopos = [
  {
    id: 'proprios',
    nome: 'Próprios',
    resumo: 'Atende apenas a própria carteira. (Pode ver colegas em Minha equipe se marcado.)',
  },
  {
    id: 'equipe',
    nome: 'Equipe',
    resumo: 'Acompanha Dashboard e distribui/move casos dentro da própria equipe.',
  },
  {
    id: 'todos',
    nome: 'Todos',
    resumo: 'Enxerga, analisa e distribui casos para todas as equipes e Sem responsável.',
  },
]

const rotuloEscopo = { proprios: 'Próprios', equipe: 'Equipe', todos: 'Todos' }

function gerarSlug(nome) {
  return normalize(nome)
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .replace(/^[0-9]+/, '')
    .slice(0, 40)
}

export function PainelRBAC({ db, usuario, versaoExterna, atualizado, eAdminGeral = true, podeGerirEquipes = true }) {
  const apenasEquipes = !eAdminGeral && podeGerirEquipes
  const [subaba, setSubaba] = useState(apenasEquipes ? 'equipes' : 'cargos')
  const [dados, setDados] = useState(null)
  const [carregando, setCarregando] = useState(true)
  const [erro, setErro] = useState('')
  const [aviso, setAviso] = useState('')
  const [versao, setVersao] = useState(0)

  useEffect(() => {
    if (!aviso) return
    const t = setTimeout(() => setAviso(''), 4500)
    return () => clearTimeout(t)
  }, [aviso])

  useEffect(() => {
    let ativo = true
    setCarregando(true)
    setErro('')
    const rpc = eAdminGeral ? 'admin_listar_rbac' : 'listar_equipes_gestao'
    db.rpc(rpc)
      .then(({ data, error }) => {
        if (!ativo) return
        if (error) {
          setErro(traduzirErro(error))
          setDados(null)
        } else {
          setDados(data)
        }
      })
      .catch(() => {
        if (ativo) setErro(apenasEquipes ? 'Não foi possível carregar as equipes.' : 'Não foi possível carregar o painel de RBAC.')
      })
      .finally(() => {
        if (ativo) setCarregando(false)
      })
    return () => { ativo = false }
  }, [db, versao, versaoExterna, eAdminGeral, apenasEquipes])

  function recarregar(msg) {
    if (msg) setAviso(msg)
    setVersao(v => v + 1)
    atualizado?.()
  }

  return (
    <section className="admin-workspace">
      {!apenasEquipes && (
        <div className="toolbar visualizacao admin-subabas" aria-label="Administração de RBAC e Equipes">
          <button type="button" aria-pressed={subaba === 'cargos'} onClick={() => setSubaba('cargos')}>
            <Shield size={15} strokeWidth={1.5} aria-hidden="true" /> Cargos e permissões
          </button>
          <button type="button" aria-pressed={subaba === 'equipes'} onClick={() => setSubaba('equipes')}>
            <Users size={15} strokeWidth={1.5} aria-hidden="true" /> Equipes
          </button>
          <button type="button" aria-pressed={subaba === 'usuarios'} onClick={() => setSubaba('usuarios')}>
            <Crown size={15} strokeWidth={1.5} aria-hidden="true" /> Usuários e distribuição
          </button>
        </div>
      )}

      {erro && <p className="erro" role="alert">{erro}</p>}
      {aviso && <p className="aviso" role="status">{aviso}</p>}

      {carregando && !dados ? (
        <section className="panel"><p role="status">{apenasEquipes ? 'Carregando equipes…' : 'Carregando estrutura de cargos, permissões e equipes…'}</p></section>
      ) : dados && !apenasEquipes && subaba === 'cargos' ? (
        <GestaoCargos db={db} dados={dados} recarregar={recarregar} setErro={setErro} />
      ) : dados && (apenasEquipes || subaba === 'equipes') ? (
        <GestaoEquipes db={db} dados={dados} recarregar={recarregar} setErro={setErro} />
      ) : dados && !apenasEquipes ? (
        <DistribuicaoUsuarios db={db} dados={dados} usuario={usuario} recarregar={recarregar} setErro={setErro} />
      ) : null}
    </section>
  )
}

function GestaoCargos({ db, dados, recarregar, setErro }) {
  const [editando, setEditando] = useState(null)
  const [codigo, setCodigo] = useState('')
  const [codigoManual, setCodigoManual] = useState(false)
  const [nome, setNome] = useState('')
  const [descricao, setDescricao] = useState('')
  const [escopo, setEscopo] = useState('proprios')
  const [selecionadas, setSelecionadas] = useState([])
  const [salvando, setSalvando] = useState(false)
  const [cargoExcluir, setCargoExcluir] = useState(null)

  const grupos = useMemo(() => {
    const mapa = new Map()
    for (const p of dados.permissoes || []) {
      const lista = mapa.get(p.grupo) || []
      lista.push(p)
      mapa.set(p.grupo, lista)
    }
    return [...mapa.entries()]
  }, [dados.permissoes])

  const mapaPerm = useMemo(() => {
    return new Map((dados.permissoes || []).map(p => [p.chave, p]))
  }, [dados.permissoes])

  function iniciarNovo() {
    setEditando({ novo: true })
    setCodigo('')
    setCodigoManual(false)
    setNome('')
    setDescricao('')
    setEscopo('proprios')
    setSelecionadas(['meu_dia.ver', 'carteira.ver', 'carteira.atender', 'notificacoes.ver', 'resumo.proprio', 'equipe.ver'])
    setErro('')
  }

  function iniciarEdicao(cargo) {
    setEditando({ novo: false, sistema: cargo.sistema, codigo: cargo.codigo })
    setCodigo(cargo.codigo)
    setCodigoManual(true)
    setNome(cargo.nome)
    setDescricao(cargo.descricao || '')
    setEscopo(cargo.escopo || 'proprios')
    setSelecionadas([...(cargo.permissoes || [])])
    setErro('')
  }

  function alternarPermissao(chave) {
    const meta = mapaPerm.get(chave)
    if (meta?.somente_admin) return
    setSelecionadas(atual => atual.includes(chave) ? atual.filter(c => c !== chave) : [...atual, chave])
  }

  function marcarGrupo(itens, marcar) {
    const chaves = itens.filter(p => !p.somente_admin).map(p => p.chave)
    setSelecionadas(atual => {
      const base = new Set(atual)
      for (const ch of chaves) {
        if (marcar) base.add(ch)
        else base.delete(ch)
      }
      return [...base]
    })
  }

  async function salvar(e) {
    e.preventDefault()
    if (salvando) return
    const cod = (editando.novo ? codigo : editando.codigo).trim().toLowerCase()
    setSalvando(true)
    setErro('')
    try {
      const { error } = await db.rpc('salvar_cargo', {
        p_codigo: cod,
        p_nome: nome.trim(),
        p_descricao: descricao.trim(),
        p_escopo: escopo,
        p_permissoes: selecionadas,
      })
      if (error) throw error
      setEditando(null)
      recarregar(editando.novo ? 'Cargo criado com sucesso.' : 'Cargo atualizado.')
    } catch (err) {
      setErro(traduzirErro(err))
    } finally {
      setSalvando(false)
    }
  }

  async function confirmarExclusao() {
    const cargo = cargoExcluir
    if (!cargo || salvando) return
    setCargoExcluir(null)
    setSalvando(true)
    setErro('')
    try {
      const { error } = await db.rpc('excluir_cargo', { p_codigo: cargo.codigo })
      if (error) throw error
      if (editando?.codigo === cargo.codigo) setEditando(null)
      recarregar('Cargo excluído.')
    } catch (err) {
      setErro(traduzirErro(err))
    } finally {
      setSalvando(false)
    }
  }

  return (
    <div className="rbac-grid">
      <section className="panel">
        <div className="admin-topo">
          <div>
            <h2>Cargos cadastrados ({dados.cargos.length})</h2>
            <p className="admin-sub">Selecione um cargo para ajustar permissões e escopo, ou crie um cargo personalizado.</p>
          </div>
          <button type="button" className="primary" onClick={iniciarNovo}>
            <Plus size={15} strokeWidth={1.5} aria-hidden="true" /> Novo cargo
          </button>
        </div>

        <div className="rbac-cards">
          {dados.cargos.map(c => (
            <article key={c.codigo} className={'rbac-card' + (editando?.codigo === c.codigo ? ' ativo' : '')}>
              <div className="rbac-card-topo">
                <div>
                  <h3>{c.nome}</h3>
                  <small className="rbac-slug">{c.codigo}</small>
                </div>
                <div className="rbac-badges">
                  <span className={'badge ' + (c.codigo === 'admin_geral' ? 'badge-alta' : c.sistema ? 'badge-novo' : 'badge-monitoramento')}>
                    {c.codigo === 'admin_geral' ? 'Admin Geral' : c.sistema ? 'Sistema' : 'Personalizado'}
                  </span>
                  <span className="badge">{rotuloEscopo[c.escopo] || c.escopo}</span>
                </div>
              </div>
              {c.descricao && <p className="rbac-desc">{c.descricao}</p>}
              <div className="rbac-card-meta">
                <span>{(c.permissoes || []).length} permissões</span>
                <span>{Number(c.total_usuarios || 0).toLocaleString('pt-BR')} usuário(s)</span>
                {Number(c.total_usuarios_inativos || 0) > 0 && <span>{Number(c.total_usuarios_inativos).toLocaleString('pt-BR')} inativo(s)</span>}
              </div>
              <div className="toolbar">
                <button type="button" onClick={() => iniciarEdicao(c)}>
                  <Edit3 size={14} strokeWidth={1.5} aria-hidden="true" /> Editar permissões
                </button>
                {!c.sistema && (
                  <button type="button" disabled={salvando || c.total_usuarios > 0 || Number(c.total_usuarios_inativos || 0) > 0}
                    title={c.total_usuarios > 0 ? 'Reatribua os usuários antes de excluir' : Number(c.total_usuarios_inativos || 0) > 0 ? 'Há contas removidas vinculadas a este cargo' : 'Excluir cargo'}
                    onClick={() => setCargoExcluir(c)}>
                    <Trash2 size={14} strokeWidth={1.5} aria-hidden="true" /> Excluir
                  </button>
                )}
              </div>
            </article>
          ))}
        </div>
      </section>

      {editando && (
        <section className="panel rbac-editor">
          <div className="admin-topo">
            <div>
              <h2>{editando.novo ? 'Novo cargo' : 'Editar cargo · ' + nome}</h2>
              <p className="admin-sub">Escolha o escopo de distribuição e marque os acessos permitidos na lista abaixo.</p>
            </div>
            <button type="button" onClick={() => setEditando(null)}>Fechar</button>
          </div>

          <form onSubmit={salvar}>
            <div className="rbac-form-linha">
              <label>
                Nome do cargo
                <input
                  value={nome}
                  maxLength={60}
                  required
                  placeholder="Ex.: Coordenador Regional"
                  onChange={e => {
                    const v = e.target.value
                    setNome(v)
                    if (editando.novo && !codigoManual) setCodigo(gerarSlug(v))
                  }}
                />
              </label>
              <label>
                Código identificador
                <input
                  value={codigo}
                  maxLength={41}
                  required
                  disabled={!editando.novo}
                  placeholder="ex.: coordenador_regional"
                  pattern="^[a-z][a-z0-9_]{1,40}$"
                  onChange={e => { setCodigoManual(true); setCodigo(e.target.value.toLowerCase()) }}
                />
              </label>
            </div>

            <label>
              Descrição (opcional)
              <input value={descricao} maxLength={240} placeholder="Explique rapidamente o papel deste cargo" onChange={e => setDescricao(e.target.value)} />
            </label>

            <div className="rbac-secao">
              <h3>Escopo de visibilidade e distribuição</h3>
              <div className="rbac-escopos">
                {escopos.map(op => {
                  const travado = editando.codigo === 'admin_geral' && op.id !== 'todos'
                  return (
                    <button
                      type="button"
                      key={op.id}
                      disabled={travado}
                      aria-pressed={escopo === op.id}
                      className={'rbac-escopo-btn' + (escopo === op.id ? ' selecionado' : '')}
                      onClick={() => setEscopo(op.id)}
                    >
                      <strong>{op.nome}</strong>
                      <small>{op.resumo}</small>
                    </button>
                  )
                })}
              </div>
            </div>

            <div className="rbac-secao">
              <h3>Checklist de permissões ({selecionadas.length} selecionadas)</h3>
              <div className="rbac-grupos">
                {grupos.map(([grupo, itens]) => {
                  const editaveis = itens.filter(i => !i.somente_admin)
                  return (
                    <article key={grupo} className="rbac-grupo">
                      <header className="rbac-grupo-topo">
                        <h4>{grupo}</h4>
                        {editaveis.length > 0 && (
                          <div className="rbac-grupo-acoes">
                            <button type="button" onClick={() => marcarGrupo(itens, true)}>Marcar tudo</button>
                            <button type="button" onClick={() => marcarGrupo(itens, false)}>Limpar</button>
                          </div>
                        )}
                      </header>
                      <div className="rbac-lista-perm">
                        {itens.map(p => {
                          const marcado = selecionadas.includes(p.chave) || (p.somente_admin && editando.codigo === 'admin_geral')
                          const travado = p.somente_admin
                          return (
                            <label key={p.chave} className={'rbac-perm-item' + (marcado ? ' marcado' : '') + (travado ? ' travado' : '')}>
                              <input
                                type="checkbox"
                                checked={marcado}
                                disabled={travado}
                                onChange={() => alternarPermissao(p.chave)}
                              />
                              <span>
                                <b>{p.nome}</b>
                                <small>{p.descricao}</small>
                                <code>{p.chave}</code>
                              </span>
                            </label>
                          )
                        })}
                      </div>
                    </article>
                  )
                })}
              </div>
            </div>

            <div className="toolbar">
              <button type="submit" className="primary" disabled={salvando}>
                <Check size={15} strokeWidth={1.5} aria-hidden="true" /> {salvando ? 'Salvando…' : editando.novo ? 'Criar cargo' : 'Salvar alterações'}
              </button>
              <button type="button" disabled={salvando} onClick={() => setEditando(null)}>Cancelar</button>
            </div>
          </form>
        </section>
      )}
      <DialogoConfirmacao
        aberto={!!cargoExcluir}
        titulo="Excluir cargo"
        descricao={cargoExcluir ? 'Excluir o cargo "' + cargoExcluir.nome + '"? Esta ação não pode ser desfeita.' : ''}
        textoConfirmar="Excluir cargo"
        perigo
        ocupado={salvando}
        onCancelar={() => setCargoExcluir(null)}
        onConfirmar={confirmarExclusao}
      />
    </div>
  )
}

function GestaoEquipes({ db, dados, recarregar, setErro }) {
  const [editando, setEditando] = useState(null)
  const [nome, setNome] = useState('')
  const [descricao, setDescricao] = useState('')
  const [liderId, setLiderId] = useState('')
  const [membros, setMembros] = useState([])
  const [buscaMembro, setBuscaMembro] = useState('')
  const [salvando, setSalvando] = useState(false)
  const [equipeExcluir, setEquipeExcluir] = useState(null)

  const ativos = useMemo(() => (dados.colaboradores || []).filter(c => c.ativo), [dados.colaboradores])
  const filtrados = useMemo(() => {
    const t = normalize(buscaMembro)
    if (!t) return ativos
    return ativos.filter(c => normalize(c.nome).includes(t) || normalize(c.cargo_nome).includes(t) || normalize(c.equipe_nome).includes(t))
  }, [ativos, buscaMembro])

  function novaEquipe() {
    setEditando({ novo: true, id: null })
    setNome('')
    setDescricao('')
    setLiderId('')
    setMembros([])
    setBuscaMembro('')
    setErro('')
  }

  function editarEquipe(eq) {
    setEditando({ novo: false, id: eq.id })
    setNome(eq.nome)
    setDescricao(eq.descricao || '')
    setLiderId(eq.lider_id || '')
    setMembros((eq.membros || []).map(m => m.id))
    setBuscaMembro('')
    setErro('')
  }

  function alternarMembro(id) {
    if (id === liderId) return
    setMembros(atual => atual.includes(id) ? atual.filter(x => x !== id) : [...atual, id])
  }

  async function salvar(e) {
    e.preventDefault()
    if (salvando) return
    setSalvando(true)
    setErro('')
    try {
      const listaFinal = liderId ? [...new Set([...membros, liderId])] : membros
      const { error } = await db.rpc('salvar_equipe', {
        p_id: editando.id,
        p_nome: nome.trim(),
        p_descricao: descricao.trim(),
        p_lider_id: liderId || null,
        p_membros: listaFinal,
      })
      if (error) throw error
      setEditando(null)
      recarregar(editando.novo ? 'Equipe criada com sucesso.' : 'Equipe atualizada.')
    } catch (err) {
      setErro(traduzirErro(err))
    } finally {
      setSalvando(false)
    }
  }

  async function confirmarExclusaoEquipe() {
    const eq = equipeExcluir
    if (!eq || salvando) return
    setEquipeExcluir(null)
    setSalvando(true)
    setErro('')
    try {
      const { error } = await db.rpc('excluir_equipe', { p_id: eq.id })
      if (error) throw error
      if (editando?.id === eq.id) setEditando(null)
      recarregar('Equipe excluída.')
    } catch (err) {
      setErro(traduzirErro(err))
    } finally {
      setSalvando(false)
    }
  }

  return (
    <div className="rbac-grid">
      <section className="panel">
        <div className="admin-topo">
          <div>
            <h2>Equipes ({dados.equipes.length})</h2>
            <p className="admin-sub">Cada equipe tem 1 líder e seus colaboradores. Membros com permissão Minha equipe veem os casos uns dos outros.</p>
          </div>
          <button type="button" className="primary" onClick={novaEquipe}>
            <Plus size={15} strokeWidth={1.5} aria-hidden="true" /> Nova equipe
          </button>
        </div>

        {!dados.equipes.length ? (
          <p className="sem-registro">Nenhuma equipe criada ainda. Clique em <b>Nova equipe</b> para montar a primeira.</p>
        ) : (
          <div className="rbac-cards">
            {dados.equipes.map(eq => (
              <article key={eq.id} className={'rbac-card' + (editando?.id === eq.id ? ' ativo' : '')}>
                <div className="rbac-card-topo">
                  <div>
                    <h3>{eq.nome}</h3>
                    <small className="texto-suave">
                      Líder: <b>{eq.lider_nome || 'Não definido'}</b>
                    </small>
                  </div>
                  <span className="badge badge-novo">{eq.total_membros} membro(s)</span>
                </div>
                {eq.descricao && <p className="rbac-desc">{eq.descricao}</p>}
                <div className="rbac-membros-chips">
                  {(eq.membros || []).map(m => (
                    <span key={m.id} className={m.e_lider ? 'badge badge-media' : 'kanban-tag'}>
                      {m.e_lider ? 'Líder · ' : ''}{m.nome}
                    </span>
                  ))}
                </div>
                <div className="rbac-card-meta">
                  <span>{Number(eq.casos_abertos || 0).toLocaleString('pt-BR')} casos abertos</span>
                </div>
                <div className="toolbar">
                  <button type="button" onClick={() => editarEquipe(eq)}>
                    <Edit3 size={14} strokeWidth={1.5} aria-hidden="true" /> Editar equipe
                  </button>
                  <button type="button" disabled={salvando} onClick={() => setEquipeExcluir(eq)}>
                    <Trash2 size={14} strokeWidth={1.5} aria-hidden="true" /> Excluir
                  </button>
                </div>
              </article>
            ))}
          </div>
        )}
      </section>

      {editando && (
        <section className="panel rbac-editor">
          <div className="admin-topo">
            <div>
              <h2>{editando.novo ? 'Nova equipe' : 'Editar equipe · ' + nome}</h2>
              <p className="admin-sub">Escolha 1 líder e marque os colaboradores (cada pessoa fica em 1 equipe por vez).</p>
            </div>
            <button type="button" onClick={() => setEditando(null)}>Fechar</button>
          </div>

          <form onSubmit={salvar}>
            <div className="rbac-form-linha">
              <label>
                Nome da equipe
                <input value={nome} maxLength={80} required placeholder="Ex.: Equipe SP Alpha" onChange={e => setNome(e.target.value)} />
              </label>
              <label>
                Líder da equipe
                <select value={liderId} onChange={e => {
                  const id = e.target.value
                  setLiderId(id)
                  if (id) setMembros(atual => atual.includes(id) ? atual : [...atual, id])
                }}>
                  <option value="">Sem líder definido</option>
                  {ativos.map(c => (
                    <option key={c.id} value={c.id}>{c.nome} · {c.cargo_nome}</option>
                  ))}
                </select>
              </label>
            </div>

            <label>
              Descrição (opcional)
              <input value={descricao} maxLength={240} placeholder="Ex.: Operação São Paulo — turno manhã" onChange={e => setDescricao(e.target.value)} />
            </label>

            <div className="rbac-secao">
              <div className="admin-topo">
                <h3>Colaboradores ({new Set([...membros, ...(liderId ? [liderId] : [])]).size} selecionados)</h3>
                <input
                  value={buscaMembro}
                  placeholder="Filtrar pessoa ou cargo…"
                  onChange={e => setBuscaMembro(e.target.value)}
                  className="input-max-240"
                />
              </div>
              <div className="rbac-lista-perm">
                {filtrados.map(c => {
                  const eLider = c.id === liderId
                  const marcado = eLider || membros.includes(c.id)
                  const outraEquipe = c.equipe_id && c.equipe_id !== editando.id
                  return (
                    <label key={c.id} className={'rbac-perm-item' + (marcado ? ' marcado' : '') + (eLider ? ' travado' : '')}>
                      <input type="checkbox" checked={marcado} disabled={eLider} onChange={() => alternarMembro(c.id)} />
                      <span>
                        <b>{c.nome} {eLider && <span className="badge badge-media">Líder</span>}</b>
                        <small>
                          {c.cargo_nome} · {Number(c.ativos_total || 0)} caso(s) aberto(s)
                          {outraEquipe ? ' · será movido de "' + c.equipe_nome + '"' : ''}
                        </small>
                      </span>
                    </label>
                  )
                })}
              </div>
            </div>

            <div className="toolbar">
              <button type="submit" className="primary" disabled={salvando}>
                <Check size={15} strokeWidth={1.5} aria-hidden="true" /> {salvando ? 'Salvando…' : editando.novo ? 'Criar equipe' : 'Salvar equipe'}
              </button>
              <button type="button" disabled={salvando} onClick={() => setEditando(null)}>Cancelar</button>
            </div>
          </form>
        </section>
      )}
      <DialogoConfirmacao
        aberto={!!equipeExcluir}
        titulo="Excluir equipe"
        descricao={equipeExcluir ? 'Excluir a equipe "' + equipeExcluir.nome + '"? Os usuários e casos continuam intactos, apenas ficarão sem equipe.' : ''}
        textoConfirmar="Excluir equipe"
        perigo
        ocupado={salvando}
        onCancelar={() => setEquipeExcluir(null)}
        onConfirmar={confirmarExclusaoEquipe}
      />
    </div>
  )
}

function DistribuicaoUsuarios({ db, dados, usuario, recarregar, setErro }) {
  const [busca, setBusca] = useState('')
  const [filtroCargo, setFiltroCargo] = useState('')
  const [filtroEquipe, setFiltroEquipe] = useState('')
  const [ocupadoId, setOcupadoId] = useState(null)
  const [cargoPendente, setCargoPendente] = useState(null)

  const lista = useMemo(() => {
    const t = normalize(busca)
    return (dados.colaboradores || []).filter(c => {
      if (!c.ativo) return false
      if (filtroCargo && c.papel !== filtroCargo) return false
      if (filtroEquipe === 'sem' && c.equipe_id) return false
      if (filtroEquipe && filtroEquipe !== 'sem' && c.equipe_id !== filtroEquipe) return false
      if (t && !normalize(c.nome).includes(t) && !normalize(c.cargo_nome).includes(t) && !normalize(c.equipe_nome).includes(t)) return false
      return true
    })
  }, [dados.colaboradores, busca, filtroCargo, filtroEquipe])

  async function confirmarTrocaCargo() {
    if (!cargoPendente) return
    const { colab, novoCargo } = cargoPendente
    setCargoPendente(null)
    setOcupadoId(colab.id)
    setErro('')
    try {
      const { error } = await db.rpc('alterar_papel_colaborador', {
        p_id: colab.id,
        p_papel: novoCargo,
        p_papel_atual: colab.papel,
      })
      if (error) throw error
      recarregar('Cargo de ' + colab.nome + ' atualizado.')
    } catch (err) {
      setErro(traduzirErro(err))
    } finally {
      setOcupadoId(null)
    }
  }

  async function trocarEquipe(colab, novaEquipeId) {
    setOcupadoId(colab.id)
    setErro('')
    try {
      const { error } = await db.rpc('definir_equipe_colaborador', {
        p_colaborador_id: colab.id,
        p_equipe_id: novaEquipeId || null,
      })
      if (error) throw error
      recarregar('Equipe de ' + colab.nome + ' atualizada.')
    } catch (err) {
      setErro(traduzirErro(err))
    } finally {
      setOcupadoId(null)
    }
  }

  return (
    <section className="panel">
      <div className="admin-topo">
        <div>
          <h2>Distribuição de usuários ({lista.length})</h2>
          <p className="admin-sub">Ajuste rapidamente o cargo e a equipe de cada usuário ativo.</p>
        </div>
      </div>
      <div className="toolbar filtros-central espaco-abaixo-16">
        <label>Buscar<input value={busca} placeholder="Nome, cargo ou equipe" onChange={e => setBusca(e.target.value)} /></label>
        <label>Cargo<select value={filtroCargo} onChange={e => setFiltroCargo(e.target.value)}>
          <option value="">Todos</option>
          {dados.cargos.map(g => <option key={g.codigo} value={g.codigo}>{g.nome}</option>)}
        </select></label>
        <label>Equipe<select value={filtroEquipe} onChange={e => setFiltroEquipe(e.target.value)}>
          <option value="">Todas</option>
          <option value="sem">Sem equipe</option>
          {dados.equipes.map(eq => <option key={eq.id} value={eq.id}>{eq.nome}</option>)}
        </select></label>
      </div>
      <div className="table">
        <table>
          <thead>
            <tr>
              <th scope="col">Colaborador</th>
              <th scope="col">Casos abertos</th>
              <th scope="col">Cargo</th>
              <th scope="col">Equipe</th>
            </tr>
          </thead>
          <tbody>
            {lista.map(c => (
              <tr key={c.id}>
                <th scope="row">
                  {c.nome}{c.id === usuario ? ' (você)' : ''}
                  {c.e_lider && <small className="block"><span className="badge badge-media">Líder</span></small>}
                </th>
                <td>{Number(c.ativos_total || 0).toLocaleString('pt-BR')}</td>
                <td>
                  {c.id === usuario ? (
                    <span>{c.cargo_nome}</span>
                  ) : (
                    <select
                      aria-label={'Cargo de ' + c.nome}
                      value={c.papel}
                      disabled={ocupadoId === c.id}
                      onChange={e => {
                        const novoCargo = e.target.value
                        const nomeCargo = dados.cargos.find(g => g.codigo === novoCargo)?.nome || novoCargo
                        setCargoPendente({ colab: c, novoCargo, nomeCargo })
                      }}
                    >
                      {dados.cargos.map(g => <option key={g.codigo} value={g.codigo}>{g.nome}</option>)}
                    </select>
                  )}
                </td>
                <td>
                  <select
                    aria-label={'Equipe de ' + c.nome}
                    value={c.equipe_id || ''}
                    disabled={ocupadoId === c.id}
                    onChange={e => trocarEquipe(c, e.target.value)}
                  >
                    <option value="">Sem equipe</option>
                    {dados.equipes.map(eq => <option key={eq.id} value={eq.id}>{eq.nome}</option>)}
                  </select>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <DialogoConfirmacao
        aberto={!!cargoPendente}
        titulo="Alterar cargo"
        descricao={cargoPendente ? 'Alterar o cargo de ' + cargoPendente.colab.nome + ' para ' + cargoPendente.nomeCargo + '?' : ''}
        textoConfirmar="Confirmar alteração"
        ocupado={!!ocupadoId}
        onCancelar={() => setCargoPendente(null)}
        onConfirmar={confirmarTrocaCargo}
      />
    </section>
  )
}
