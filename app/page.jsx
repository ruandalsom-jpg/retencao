'use client'

import { createClient } from '@supabase/supabase-js'
import Link from 'next/link'
import { useEffect, useRef, useState } from 'react'
import { ArrowLeft, ArrowRight, Calendar, Clock, Eye, EyeOff, MessageCircle, Star, User } from 'lucide-react'
import { carregarPracasDisponiveis, hoje, normalize, topicosRelatados, traduzirErro } from './operacao.mjs'
import { DialogoConfirmacao } from './confirmacao'
import { Avatar, PerfilUsuario } from './perfil'
import { MeuDia, PainelAtendimentos, PainelColaborador } from './atendimentos'
import { indicador, tendenciaSemanal, eSemanaParcial, rotuloSemanaBase } from './indicadores.mjs'
import { useCentral, MenuLateral, CentralPendente, Distribuicao, Novidades, HistoricoLotes, PainelEquipe, UsuariosAprovados } from './central'
import { NovosEntregadores } from './novos-entregadores'
import { EspacoAdmin } from './gestao-admin'
import { PainelRBAC } from './rbac-admin'
import { MinhaEquipe } from './minha-equipe'

const url = process.env.NEXT_PUBLIC_SUPABASE_URL
const key = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY
const db = url && key ? createClient(url, key) : null
const etapas = { novo:'Novos casos', em_contato:'Em contato', aguardando:'Aguardando retorno', recuperado:'Recuperados', encerrado:'Encerrados' }
const rotuloDesfecho = {
  recuperado_humano: 'Recuperado (atendimento)',
  encerrado_manual: 'Encerrado manualmente',
  saiu_monitoramento: 'Monitoramento (1 sem.)',
  inativo_longo: 'Inativo longo (9+ sem.)',
  saiu_base: 'Saiu da base (2 sem.)',
}
const rotuloEvento = {
  fechado_manual: 'Encerrado manualmente',
  recuperado_manual: 'Recuperado (atendimento)',
  saiu_monitoramento: 'Saiu por Monitoramento (1 sem.)',
  inativo_longo: 'Inativo longo (9+ sem.)',
  saiu_base: 'Arquivado (ausente 2 sem.)',
  reaberto_risco: 'Reaberto para o limbo',
  reaberto_manual: 'Reaberto manualmente',
  movido_etapa: 'Mudança de etapa',
  atribuido: 'Atribuído',
  devolvido_limbo: 'Devolvido para Sem responsável',
  telefone_atualizado: 'Contato atualizado',
  canal_preferido_atualizado: 'Canal confirmado',
}
const colunasKanban = { ...Object.fromEntries(Object.entries(etapas).slice(0, 3)), monitoramento: 'Monitoramento' }
function dataHoraCurta(v) {
  if (!v) return ''
  return new Date(v).toLocaleString('pt-BR', { timeZone: 'America/Sao_Paulo', day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' })
}
function dataCurta(v) {
  if (!v) return ''
  return new Date(v).toLocaleDateString('pt-BR', { timeZone: 'America/Sao_Paulo', day: '2-digit', month: '2-digit' })
}
function ultimaAberturaEfetiva(item) {
  const datas = [item?.ultimo_acesso_em, item?.ultimo_contato_em, item?.visto_em].filter(Boolean)
  if (!datas.length) return null
  return datas.sort((a, b) => Date.parse(b) - Date.parse(a))[0]
}
const selecaoCampos = 'id,entregador_id,praca,semana_entrada,motivo,prioridade,responsavel_id,aberto,etapa,proximo_contato,nome_entregador:dados_origem->>NomeDriver,destaque:dados_origem->>Destaque,canal_preferido:dados_origem->>CanalPreferido'
const emDestaque = item => item?.destaque === 'true' || item?.destaque === true || item?.dados_origem?.Destaque === true || item?.dados_origem?.Destaque === 'true'
const limiteLista = 20
const limiteKanban = 20
const etapasAbertas = Object.keys(etapas).slice(0, 3)

function Badge({valor}) {
  const chave=normalize(valor).replace(/[^a-z0-9]+/g,'-')
  return <span className={'badge badge-'+chave}>{{media:'Média',reativacao:'Reativação'}[chave] || valor || '—'}</span>
}
function BadgeCanal({canal,prefixo=''}) {
  if (!canal) return null
  const chave=normalize(canal).replace(/[^a-z0-9]+/g,'-')
  const classe=['whatsapp','telegram','ligacao'].includes(chave)?'badge-canal-'+chave:'badge-canal-outro'
  return <span className={'badge '+classe}>{prefixo}{canal}</span>
}
function dataBR(valor) {
  return valor ? valor.split('-').reverse().join('/') : '—'
}
function normalizarTelefoneBR(valor) {
  const dig = String(valor || '').replace(/[^0-9]/g, '').replace(/^0+/, '')
  if (/^55[0-9]{10,11}$/.test(dig)) return dig.slice(2)
  if (/^[0-9]{10,11}$/.test(dig)) return dig
  return ''
}
function formatarTelefoneBR(valor) {
  const dig = normalizarTelefoneBR(valor)
  if (!dig) return String(valor || '').trim()
  if (dig.length === 11) return `(${dig.slice(0,2)}) ${dig.slice(2,7)}-${dig.slice(7)}`
  return `(${dig.slice(0,2)}) ${dig.slice(2,6)}-${dig.slice(6)}`
}
function somarDiasISO(isoBase, dias) {
  const d = new Date((isoBase || hoje()) + 'T12:00:00Z')
  d.setUTCDate(d.getUTCDate() + dias)
  return d.toISOString().slice(0, 10)
}
function proximaSegundaISO(isoBase) {
  const d = new Date((isoBase || hoje()) + 'T12:00:00Z')
  const resto = (8 - d.getUTCDay()) % 7 || 7
  d.setUTCDate(d.getUTCDate() + resto)
  return d.toISOString().slice(0, 10)
}
function gerarRoteiroWhatsApp(nomeCompleto, motivo, prioridade) {
  const bruto = String(nomeCompleto || '').trim().split(/\s+/)[0] || ''
  const primeiro = bruto ? bruto[0].toUpperCase() + bruto.slice(1).toLowerCase() : ''
  const saudacao = primeiro ? `Olá, ${primeiro}! Tudo bem?` : 'Olá! Tudo bem?'
  const m = normalize(motivo)
  const p = normalize(prioridade)
  if (p === 'monitoramento' || m.includes('recupera')) {
    return `${saudacao} Aqui é da equipe de relacionamento com entregadores. Vimos que você retomou as entregas recentemente e passamos para saber se está tudo certo com o app e a operação na sua região.`
  }
  if (p === 'reativacao' || m.includes('prolongada')) {
    return `${saudacao} Aqui é da equipe de relacionamento com entregadores. Notamos que faz algumas semanas que você não roda conosco e gostaríamos de saber se pretende retomar e se podemos ajudar a destravar algo no app ou cadastro.`
  }
  if (m.includes('queda')) {
    return `${saudacao} Aqui é da equipe de relacionamento com entregadores. Percebemos uma redução recente nas suas entregas e queríamos entender se houve alguma dificuldade com demanda, veículo ou app na sua região para te apoiar.`
  }
  return `${saudacao} Aqui é da equipe de relacionamento com entregadores. Vimos uma pausa recente na sua operação e gostaríamos de entender se aconteceu algo com veículo, app ou disponibilidade para te ajudar a voltar a rodar.`
}

async function lerHistorico(consulta) {
  const registros=[]
  const tamanho=200
  for (let inicio=0;;inicio+=tamanho) {
    const {data,error}=await consulta().range(inicio,inicio+tamanho-1)
    if (error) throw error
    registros.push(...data)
    if (data.length<tamanho) return registros
  }
}

export default function Home() {
  const [cadastro,setCadastro] = useState(false)
  const [mensagem,setMensagem] = useState('')
  const [sessao,setSessao] = useState(undefined)
  const [erro,setErro] = useState('')
  const [ocupado,setOcupado] = useState(false)
  useEffect(()=>{
    if (!db) return
    const {data:{subscription}}=db.auth.onAuthStateChange((_evento,s)=>setSessao(s))
    return ()=>subscription.unsubscribe()
  },[])
  async function entrar(evento) {
    evento.preventDefault()
    const form=new FormData(evento.currentTarget)
    setOcupado(true);setErro('');setMensagem('')
    try {
      const email=String(form.get('email')).trim()
      const password=String(form.get('senha'))
      if (cadastro) {
        const nome=String(form.get('nome')).trim()
        if (!nome) { setErro('Informe seu nome.'); return }
        const {data,error}=await db.auth.signUp({
          email,password,options:{data:{nome},emailRedirectTo:window.location.origin},
        })
        if (error?.code === 'over_email_send_rate_limit' || /email rate limit exceeded/i.test(error?.message || '')) {
          setErro('O envio do e-mail de confirmação atingiu o limite. Aguarde antes de tentar novamente ou peça ajuda ao supervisor.')
        } else if (error?.code === 'email_address_not_authorized') {
          setErro('O serviço de e-mail ainda não pode enviar a confirmação para este endereço. Fale com o supervisor.')
        } else if (error) setErro(error.message)
        else if (!data.session) {
          setCadastro(false)
          setMensagem('Confira seu e-mail para confirmar o cadastro. Depois, aguarde a aprovação do supervisor.')
        }
      } else {
        const {error}=await db.auth.signInWithPassword({email,password})
        if (error) setErro('Não foi possível entrar. Confira o e-mail e a senha ou fale com o supervisor.')
      }
    } catch { setErro('Conexão indisponível. Tente novamente.') }
    finally { setOcupado(false) }
  }
  if (sessao) return <CRM key={sessao.user.id} usuario={sessao.user.id} conta={sessao.user}/>
  return <main className="login-shell"><section className="panel login">
    <header><span className="logo-sistema"><img src="/logo.png" alt="Logo CR"/></span><span className="brand">Operações</span></header>
    <h1>Retenção de Frota</h1><p className="login-descricao">Carteira, atendimentos e evolução semanal de entregadores</p>
    <h2>{cadastro?'Crie sua conta':'Acesse sua carteira'}</h2>
    {!db ? <p className="aviso">Conexão com o Supabase pendente neste ambiente.</p> :
      sessao===undefined ? <p role="status">Verificando sessão…</p> :
      <form key={cadastro?'cadastro':'login'} onSubmit={entrar}>
        {cadastro && <label>Nome<input name="nome" autoComplete="name" maxLength={150} required/></label>}
        <label>E-mail<input type="email" name="email" autoComplete="username" required/></label>
        <label>Senha<input type="password" name="senha" autoComplete={cadastro?"new-password":"current-password"} minLength={cadastro?8:undefined} required/></label>
        <button className="primary" disabled={ocupado}>{ocupado?'Aguarde…':cadastro?'Criar conta':'Entrar'}</button>
        <button type="button" disabled={ocupado} onClick={()=>{setCadastro(!cadastro);setErro('');setMensagem('')}}>{cadastro?'Voltar ao login':'Criar uma conta'}</button>
      </form>}
    {mensagem && <p className="aviso" role="status">{mensagem}</p>}
    {erro && <p className="erro" role="alert">{erro}</p>}
    <p><Link href="/demo">Abrir demonstração com dados fictícios</Link></p>
  </section></main>
}

function CRM({usuario,conta}) {
  const [perfil,setPerfil]=useState(null)
  const [acesso,setAcesso]=useState(null)
  const [membrosEquipeIds,setMembrosEquipeIds]=useState([])
  const [pendente,setPendente]=useState(false)
  const [desativado,setDesativado]=useState(false)
  const [revisao,reverPerfil]=useState(0)
  const [pedidos,setPedidos]=useState([])
  const [equipe,setEquipe]=useState([])
  const [aba,setAba]=useState('Carteira')
  const [versao,reler]=useState(0)
  const [erro,setErro]=useState('')
  const [aviso,setAviso]=useState('')
  const [carregando,setCarregando]=useState(true)
  const [ocupado,setOcupado]=useState(false)
  const [colunas,setColunas]=useState([])
  const [paginas,setPaginas]=useState({})
  const [semana,setSemana]=useState('')
  const [semanasEntrada,setSemanasEntrada]=useState(null)
  const [erroSemanas,setErroSemanas]=useState(false)
  const [visao,setVisao]=useState('lista')
  const [modoCarteira,setModoCarteira]=useState('ativos')
  const [logDados,setLogDados]=useState({total:0,pagina:0,limite:20,itens:[]})
  const [logPagina,setLogPagina]=useState(0)
  const [logDesfecho,setLogDesfecho]=useState('')
  const [logCarregando,setLogCarregando]=useState(false)
  const [logErro,setLogErro]=useState('')
  const [busca,setBusca]=useState('')
  const [prioridade,setPrioridade]=useState('')
  const [etapaFiltro,setEtapaFiltro]=useState('')
  const [praca,setPraca]=useState('')
  const [pracasDisponiveis,setPracasDisponiveis]=useState([])
  const [recorteRetornos,setRecorteRetornos]=useState('todos')
  const [linha,setLinha]=useState(null)
  const [modoLinha,setModoLinha]=useState('evolucao')
  const [erroLinha,setErroLinha]=useState('')
  const [abrirDetalhesDash,setAbrirDetalhesDash]=useState(false)
  const [filtro,setFiltro]=useState('')
  const [ids,setIds]=useState([])
  const [dono,setDono]=useState('')
  const [detalhe,setDetalhe]=useState(null)
  const [pedidoAprovar,setPedidoAprovar]=useState(null)
  const tem=chave=>acesso?.permissoes?acesso.permissoes.includes(chave)||Boolean(acesso.e_admin_geral):null
  const fallbackSupervisor=['supervisor','analista_dados'].includes(perfil?.papel)
  const escopo=acesso?.escopo||(fallbackSupervisor?'todos':'proprios')
  const eAdminGeral=Boolean(acesso?.e_admin_geral)
  const podeGerirEquipes=Boolean(tem('equipes.gerir'))
  const podeDistribuir=tem('distribuicao.ver')??fallbackSupervisor
  const podeMoverMassa=tem('massa.mover')??fallbackSupervisor
  const podeDemandas=tem('demandas.gerir')??fallbackSupervisor
  const podeOrganizacao=podeMoverMassa||podeDemandas
  const podeLotes=tem('lotes.ver')??fallbackSupervisor
  const podeDashboardEquipe=(tem('dashboard.equipe')??fallbackSupervisor)&&escopo!=='proprios'
  const podeAprovar=tem('acessos.aprovar')??fallbackSupervisor
  const podeGerirPapeis=tem('acessos.gerir_papeis')??fallbackSupervisor
  const podeDesativar=tem('acessos.desativar_reativar')??fallbackSupervisor
  const podeAcessos=podeAprovar||podeGerirPapeis||podeDesativar
  const podeMinhaEquipe=tem('equipe.ver')??false
  const podeAtender=tem('carteira.atender')??true
  const supervisor=podeDashboardEquipe||escopo==='todos'
  useEffect(()=>{
    if(!perfil || !['Carteira','Dashboard','Retornos'].includes(aba))return
    let ativo=true
    setErroSemanas(false)
    async function carregarSemanas(){
      const semanas=[]
      while(ativo){
        let consulta=db.from('casos').select('semana_entrada').order('semana_entrada',{ascending:false}).limit(1)
        if(semanas.length)consulta=consulta.lt('semana_entrada',semanas.at(-1))
        const {data,error}=await consulta
        if(error)throw error
        if(!data.length)break
        semanas.push(data[0].semana_entrada)
      }
      if(ativo)setSemanasEntrada(semanas)
    }
    carregarSemanas().catch(()=>{if(ativo)setErroSemanas(true)})
    return()=>{ativo=false}
  },[perfil,aba,versao])
  useEffect(()=>{
    if(!perfil)return
    let ativo=true
    carregarPracasDisponiveis(db).then(lista=>{if(ativo)setPracasDisponiveis(lista)}).catch(()=>{})
    return()=>{ativo=false}
  },[db,perfil,versao])
  const central=useCentral(db,perfil,versao)
  const [responsavelGestao,setResponsavelGestao]=useState('')
  const [recorteLote,setRecorteLote]=useState(null)
  const [soNovos,setSoNovos]=useState(false)
  const [soDestaque,setSoDestaque]=useState(false)
  const [soSemTentativa,setSoSemTentativa]=useState(false)
  const [filtroCanal,setFiltroCanal]=useState('')
  const [filaAtiva,setFilaAtiva]=useState([])
  const [suportaAtividade,setSuportaAtividade]=useState(true)
  const campos=selecaoCampos+(central.pronto?',ultima_semana,prioridade_atual,atribuido_em,visto_em':'')+(central.pronto&&suportaAtividade?',ultimo_contato_em,ultimo_contato_resultado,ultimo_acesso_em':'')
  const centralAberta=['Distribuição','Organização','Novidades','Lotes','Perfil','Meu dia','Novos entregadores','Minha equipe','Equipes','Administração'].includes(aba)
  useEffect(()=>{
    if (!aviso) return
    const timer=setTimeout(()=>setAviso(''),4000)
    return ()=>clearTimeout(timer)
  },[aviso])
  useEffect(()=>{
    let ativo=true
    async function carregarPerfil(){
      let res=await db.from('colaboradores').select('id,nome,papel,ativo').eq('id',usuario).maybeSingle()
      if(res.error?.code==='42703'){
        res=await db.from('colaboradores').select('id,nome,papel').eq('id',usuario).maybeSingle()
      }
      if (!ativo) return
      if (res.data && res.data.ativo===false) {
        setPerfil(null);setAcesso(null);setPendente(false);setDesativado(true);setCarregando(false)
        return
      }
      setDesativado(false)
      setPerfil(res.data)
      setPendente(!res.error && !res.data)
      if (res.error) setErro('Não foi possível consultar seu perfil. Verifique a configuração do banco.')
      if (res.error || !res.data) setCarregando(false)
      if (res.data) {
        const rbacRes = await db.rpc('meu_acesso')
        if (!ativo) return
        if (!rbacRes.error && rbacRes.data) {
          setAcesso(rbacRes.data)
          if (rbacRes.data.equipe?.id) {
            const memRes = await db.from('equipe_membros').select('colaborador_id').eq('equipe_id', rbacRes.data.equipe.id)
            if (ativo && !memRes.error) setMembrosEquipeIds((memRes.data || []).map(m => m.colaborador_id))
          } else {
            setMembrosEquipeIds([])
          }
        } else {
          setAcesso(null)
          setMembrosEquipeIds([])
        }
      }
    }
    carregarPerfil()
    return ()=>{ativo=false}
  },[usuario,revisao,versao])
  useEffect(()=>{
    if (!perfil) return
    let ativo=true
    if (podeDashboardEquipe || podeDistribuir) {
      db.rpc('carga_colaboradores').then(async ({data,error})=>{
        if (!ativo) return
        if (!error && data) { setEquipe(data.map(c=>({id:c.id,nome:c.nome}))); return }
        const fb=await db.from('colaboradores').select('id,nome').eq('papel','colaborador').neq('ativo',false).order('nome')
        if (!ativo) return
        if (fb.error?.code==='42703') {
          const fb2=await db.from('colaboradores').select('id,nome').eq('papel','colaborador').order('nome')
          if (ativo && !fb2.error) setEquipe(fb2.data)
        } else if (!fb.error) setEquipe(fb.data)
      })
    }
    return ()=>{ativo=false}
  },[perfil,podeDashboardEquipe,podeDistribuir,versao])
  useEffect(()=>{
    if (!perfil) return
    if(['Distribuição','Organização','Novidades','Lotes','Perfil','Meu dia','Novos entregadores','Minha equipe','Equipes','Administração'].includes(aba) || (aba==='Dashboard' && (!podeDashboardEquipe || !abrirDetalhesDash))){setCarregando(false);return}
    if(aba==='Carteira' && modoCarteira==='log'){setCarregando(false);return}
    let ativo=true
    setCarregando(true)
    if (aba==='Acessos') {
      if (!podeAprovar) { setPedidos([]); setCarregando(false); return ()=>{ativo=false} }
      db.rpc('pedidos_de_acesso').then(({data,error})=>{
        if (!ativo) return
        if (error) {setPedidos([]);setErro(traduzirErro(error))}
        else setPedidos(data)
        setCarregando(false)
      })
      return ()=>{ativo=false}
    }
    const chaves=aba==='Distribuição'?['lote']:aba==='Retornos'?['retornos']:aba==='Carteira'&&visao==='lista'?['lista']:aba==='Carteira'?['novo','em_contato','aguardando','monitoramento']:Object.keys(etapas)
    Promise.all(chaves.map(async etapa=>{
      const pagina=paginas[etapa]||0
      const limite=aba==='Carteira' && visao==='kanban' ? limiteKanban : limiteLista
      let consulta=db.from('casos').select(campos,{count:'exact'})
      if (etapa==='lote') consulta=consulta.eq('aberto',true)
      else if (etapa==='retornos') {
        consulta=db.from('casos').select(campos,{count:'exact'}).eq('aberto',true)
          .not('proximo_contato','is',null).order('proximo_contato').order('id')
        const dia=hoje()
        if (recorteRetornos==='vencidos') consulta=consulta.lt('proximo_contato',dia)
        if (recorteRetornos==='hoje') consulta=consulta.eq('proximo_contato',dia)
        if (recorteRetornos==='futuros') consulta=consulta.gt('proximo_contato',dia)
      } else if (etapa==='lista') {
        consulta=db.from('casos').select(campos+',subpraca:dados_origem->>"Subpraça Principal",evolucao_semanal(semana,prioridade,indicadores)',{count:'exact'})
          .order('semana',{referencedTable:'evolucao_semanal',ascending:false})
          .limit(2,{referencedTable:'evolucao_semanal'})
      } else if (etapa==='monitoramento') {
        consulta=db.from('casos').select(campos+',evolucao_semanal(semana,prioridade,indicadores)',{count:'exact'})
          .eq('aberto',true)
          .ilike('prioridade_atual','monitoramento')
          .order('semana',{referencedTable:'evolucao_semanal',ascending:false})
          .limit(2,{referencedTable:'evolucao_semanal'})
      } else {
        consulta=db.from('casos').select(campos+',evolucao_semanal(semana,prioridade,indicadores)',{count:'exact'}).eq('etapa',etapa)
          .order('semana',{referencedTable:'evolucao_semanal',ascending:false})
          .limit(2,{referencedTable:'evolucao_semanal'})
        if (aba==='Carteira' && visao==='kanban') {
          consulta=consulta.not('prioridade_atual','ilike','monitoramento')
        }
      }
      if (aba==='Carteira' || aba==='Distribuição') {
        if (aba==='Carteira' && modoCarteira==='ativos') consulta=consulta.eq('aberto',true)
        const trecho=busca.trim().replace(/[^\p{L}\p{N} ._-]/gu,'').trim()
        if (trecho) consulta=consulta.or('id.ilike.%'+trecho+'%,entregador_id.ilike.%'+trecho+'%,motivo.ilike.%'+trecho+'%,dados_origem->>NomeDriver.ilike.%'+trecho+'%')
        if (prioridade) {
          const vars=prioridade==='Média'?['Media','Média']:prioridade==='Reativação'?['Reativacao','Reativação']:[prioridade]
          consulta=consulta.in(central.pronto?'prioridade_atual':'prioridade',vars)
        }
        if (etapaFiltro) consulta=consulta.eq('etapa',etapaFiltro)
      }
      if (praca.trim()) consulta=consulta.ilike('praca','%'+praca.trim()+'%')
      if (semana) consulta=consulta.eq('semana_entrada',semana)
      if ((aba==='Carteira' || aba==='Retornos') && escopo==='proprios') {
        consulta=consulta.eq('responsavel_id',usuario)
      } else if (supervisor && filtro) {
        consulta=filtro==='livre'?consulta.is('responsavel_id',null):consulta.eq('responsavel_id',filtro)
      }
      if(aba==='Carteira' && soDestaque)consulta=consulta.eq('dados_origem->>Destaque','true')
      if(aba==='Carteira' && modoCarteira==='ativos' && filtroCanal)consulta=consulta.eq('dados_origem->>CanalPreferido',filtroCanal)
      if(aba==='Carteira' && modoCarteira==='ativos' && soSemTentativa && suportaAtividade)consulta=consulta.is('ultimo_contato_em',null)
      if(central.pronto && aba==='Carteira'){
        // Order in the database, before pagination: unseen assignments always lead.
        // Unassigned cases also have visto_em=null, so atribuido_em must put nulls last.
        consulta=consulta.order('visto_em',{ascending:true,nullsFirst:true})
          .order('atribuido_em',{ascending:false,nullsFirst:false})
        if(soNovos)consulta=consulta.eq('aberto',true).eq('responsavel_id',usuario).not('atribuido_em','is',null).is('visto_em',null)
        if(recorteLote){
          const rel=recorteLote.tipo==='lote'?'lote_itens':'novidade_itens'
          const coluna=recorteLote.tipo==='lote'?'lote_id':'novidade_id'
          const selecao=campos+(etapa==='lista'?',subpraca:dados_origem->>"Subpraça Principal",evolucao_semanal(semana,prioridade,indicadores)':',evolucao_semanal(semana,prioridade,indicadores)')
          consulta=consulta.select(selecao+','+rel+'!inner('+coluna+')',{count:'exact'}).eq(rel+'.'+coluna,recorteLote.id)
        }
      }
      if(etapa!=='retornos')consulta=consulta.order('semana_entrada',{ascending:false}).order('id')
      const {data,count,error}=await consulta.range(pagina*limite,pagina*limite+limite-1)
      if (error) {
        if (error.code==='42703' && suportaAtividade) {
          setSuportaAtividade(false)
          return {etapa,pagina,limite,total:0,casos:[],retry:true}
        }
        throw error
      }
      return {etapa,pagina,limite,total:count,casos:data}
    })).then(dados=>{
      if (!ativo) return
      if (dados.some(d=>d.retry)) return
      const ajustes=dados.filter(c=>c.pagina>Math.max(0,Math.ceil(c.total/c.limite)-1))
      if (ajustes.length) setPaginas(valor=>({...valor,...Object.fromEntries(
        ajustes.map(c=>[c.etapa,Math.max(0,Math.ceil(c.total/c.limite)-1)])
      )}))
      else setColunas(dados.map(coluna=>({...coluna,aba,visao})))
    })
      .catch(e=>{if(ativo)setErro(traduzirErro(e))})
      .finally(()=>{if(ativo)setCarregando(false)})
    return ()=>{ativo=false}
  },[perfil,aba,paginas,semana,praca,filtro,versao,supervisor,escopo,recorteRetornos,visao,busca,prioridade,etapaFiltro,central.pronto,recorteLote,soNovos,soDestaque,soSemTentativa,filtroCanal,usuario,modoCarteira,suportaAtividade,abrirDetalhesDash,podeDashboardEquipe])

  useEffect(()=>{
    if(!perfil || aba!=='Carteira' || modoCarteira!=='log')return
    let ativo=true
    setLogCarregando(true);setLogErro('')
    db.rpc('meu_log_de_casos',{
      p_pagina:logPagina,
      p_busca:busca.trim()||null,
      p_desfecho:logDesfecho||null,
    }).then(({data,error})=>{
      if(!ativo)return
      if(error){setLogErro(traduzirErro(error,'Não foi possível carregar o log de casos.'));setLogDados({total:0,pagina:0,limite:20,itens:[]})}
      else if(data)setLogDados(data)
    }).catch(()=>{if(ativo)setLogErro('Não foi possível carregar o log de casos.')})
      .finally(()=>{if(ativo)setLogCarregando(false)})
    return()=>{ativo=false}
  },[perfil,aba,modoCarteira,logPagina,busca,logDesfecho,versao])

  useEffect(()=>{
    if (!supervisor || aba!=='Dashboard' || !abrirDetalhesDash) return
    let ativo=true
    setLinha(null);setErroLinha('')
    async function carregar() {
      const consolidado=new Map()
      const entrada=modoLinha==='entrada'
      const caminho=entrada?'':'casos.'
      const tamanho=500
      for (let inicio=0; ativo; inicio+=tamanho) {
        let consulta=entrada
          ? db.from('casos').select('semana_entrada,prioridade').order('id')
          : db.from('evolucao_semanal').select('semana,prioridade,casos!inner()').order('caso_id').order('semana')
        if (semana) consulta=consulta.eq(entrada?'semana_entrada':'semana',semana)
        if (praca.trim()) consulta=consulta.ilike(caminho+'praca','%'+praca.trim()+'%')
        if (filtro) consulta=filtro==='livre'?consulta.is(caminho+'responsavel_id',null):consulta.eq(caminho+'responsavel_id',filtro)
        const {data,error}=await consulta.range(inicio,inicio+tamanho-1)
        if (error) throw error
        for (const row of data) {
          const periodo=row.semana || row.semana_entrada
          const chave=normalize(row.prioridade)
          const grupo=consolidado.get(periodo) || {alta:0,media:0,monitoramento:0,reativacao:0,outros:0}
          grupo[Object.hasOwn(grupo,chave)?chave:'outros']++
          consolidado.set(periodo,grupo)
        }
        if (data.length<tamanho) break
      }
      if (ativo) setLinha([...consolidado].sort(([a],[b])=>b.localeCompare(a)))
    }
    carregar().catch(()=>{if(ativo)setErroLinha('Não foi possível carregar a evolução semanal.')})
    return ()=>{ativo=false}
  },[supervisor,aba,semana,praca,filtro,modoLinha,versao,abrirDetalhesDash])

  const exibidas=colunas.filter(c=>c.aba===aba && c.visao===visao)
  function recorte() { setPaginas({});setLogPagina(0);setIds([]);setErro('');setAviso('');setDetalhe(null) }
  function navegar(novaAba){setResponsavelGestao('');setAba(novaAba);setModoCarteira('ativos');setLogDesfecho('');setRecorteLote(null);setSoNovos(false);setSoDestaque(false);setSoSemTentativa(false);setFiltroCanal('');recorte()}
  function abrirLog(desfecho=''){setResponsavelGestao('');setRecorteLote(null);setSoNovos(false);setSoDestaque(false);setSoSemTentativa(false);setFiltroCanal('');setBusca('');setLogDesfecho(desfecho);setModoCarteira('log');setAba('Carteira');recorte()}
  function abrirRecorte(selecao){setRecorteLote(selecao);setModoCarteira('ativos');setSoNovos(false);setSoDestaque(false);setSoSemTentativa(false);setFiltroCanal('');setSemana('');setPraca('');setFiltro('');setBusca('');setPrioridade('');setEtapaFiltro('');setVisao('lista');setAba('Carteira');recorte()}
  async function alternarDestaque(caso) {
    if (ocupado) return
    const proximo=!emDestaque(caso)
    setOcupado(true);setErro('');setAviso('')
    try {
      const {error}=await db.rpc('alternar_destaque',{p_id:caso.id,p_destaque:proximo})
      if (error) throw error
      setDetalhe(atual=>atual?.caso.id===caso.id
        ? {...atual,caso:{...atual.caso,destaque:proximo,dados_origem:{...(atual.caso.dados_origem||{}),Destaque:proximo}}}
        : atual)
      setColunas(lista=>lista.map(col=>({
        ...col,
        casos:col.casos.map(item=>item.id===caso.id
          ? {...item,destaque:proximo,dados_origem:{...(item.dados_origem||{}),Destaque:proximo}}
          : item),
      })))
      setAviso(proximo?'Entregador colocado em destaque.':'Destaque removido.')
    } catch(e) {setErro(traduzirErro(e))}
    finally {setOcupado(false)}
  }
  async function definirCanalPreferido(caso, canal) {
    if (ocupado) return
    const proximo = (caso.dados_origem?.CanalPreferido || '') === canal ? '' : canal
    setOcupado(true);setErro('');setAviso('')
    try {
      const {data,error}=await db.rpc('definir_canal_preferido',{p_id:caso.id,p_canal:proximo})
      if (error) throw error
      const novaOrigem=data?.dados_origem || caso.dados_origem || {}
      const hist=await carregarHistoricoCaso(caso.id)
      setDetalhe(atual=>atual?.caso.id===caso.id
        ? {...atual,caso:{...atual.caso,canal_preferido:data?.canal_preferido||null,dados_origem:novaOrigem},eventos:hist.eventos}
        : atual)
      setColunas(lista=>lista.map(col=>({
        ...col,
        casos:col.casos.map(item=>item.id===caso.id
          ? {...item,canal_preferido:data?.canal_preferido||null,dados_origem:{...(item.dados_origem||{}),CanalPreferido:data?.canal_preferido||null}}
          : item),
      })))
      setAviso(data?.canal_preferido?'Contato confirmado por '+data.canal_preferido+'.':'Canal confirmado removido.')
    } catch(e) {setErro(traduzirErro(e))}
    finally {setOcupado(false)}
  }
  async function atualizarContatoDriver(caso, novoTelefone) {
    if (ocupado) return false
    setOcupado(true);setErro('');setAviso('')
    try {
      const {data,error}=await db.rpc('atualizar_contato_driver',{p_id:caso.id,p_telefone:novoTelefone})
      if (error) throw error
      const novaOrigem=data?.dados_origem || caso.dados_origem || {}
      const hist=await carregarHistoricoCaso(caso.id)
      setDetalhe(atual=>atual?.caso.id===caso.id
        ? {
            ...atual,
            caso:{...atual.caso,dados_origem:novaOrigem},
            eventos:hist.eventos,
            reaberturaBloqueadaAte:data?.reabertura_bloqueada_ate ?? null,
          }
        : atual)
      setAviso(data?.telefone_novo?'Contato do entregador atualizado.':'Contato restaurado para o número da base.')
      return true
    } catch(e) {
      setErro(traduzirErro(e))
      return false
    } finally {setOcupado(false)}
  }
  const indiceFila = detalhe?.caso ? filaAtiva.indexOf(detalhe.caso.id) : -1
  const anteriorFilaId = indiceFila > 0 ? filaAtiva[indiceFila - 1] : null
  const proximoFilaId = indiceFila >= 0 && indiceFila < filaAtiva.length - 1 ? filaAtiva[indiceFila + 1] : null

  function localizarOuCriarCasoFila(idAlvo) {
    for (const col of colunas) {
      const achado = col.casos?.find(x => x.id === idAlvo)
      if (achado) return achado
    }
    return { id: idAlvo, aberto: true }
  }

  async function salvar(funcao, parametros, mensagem, avancarProximo = false) {
    if (ocupado) return
    const proxId = avancarProximo ? proximoFilaId : null
    setOcupado(true);setErro('');setAviso('')
    try {
      const {error}=await db.rpc(funcao,parametros)
      if (error) {
        if(funcao==='alterar_papel_colaborador' && error.code==='PGRST202')
          throw Error('A gestão de cargos ainda precisa ser ativada no banco de dados.')
        throw error
      }
      setIds([]);reler(v=>v+1);setAviso(mensagem)
      if (proxId) {
        setOcupado(false)
        abrir(localizarOuCriarCasoFila(proxId))
        return
      }
      setDetalhe(null)
    } catch(e) {setErro(traduzirErro(e))}
    finally {setOcupado(false)}
  }
  async function carregarHistoricoCaso(casoId) {
    const {data,error}=await db.rpc('historico_completo_entregador',{p_caso_id:casoId})
    if (!error && data) return {
      evolucao:data.evolucao||[],
      contatos:data.contatos||[],
      eventos:data.eventos||[],
      totalCiclos:data.total_ciclos||1,
      ultimoDesfecho:data.ultimo_desfecho||null,
      reaberturaBloqueadaAte:data.reabertura_bloqueada_ate||null,
      vistoEm:data.visto_em||null,
      ultimoContatoEm:data.ultimo_contato_em||null,
      ultimoContatoPorNome:data.ultimo_contato_por_nome||null,
      ultimoContatoResultado:data.ultimo_contato_resultado||null,
      ultimoAcessoEm:data.ultimo_acesso_em||null,
      ultimoAcessoPorNome:data.ultimo_acesso_por_nome||null,
    }
    const [e,c]=await Promise.all([
      lerHistorico(()=>db.from('evolucao_semanal').select('semana,prioridade,indicadores').eq('caso_id',casoId).order('semana',{ascending:false})),
      lerHistorico(()=>db.from('contatos').select('id,canal,resultado,observacao,criado_em,retorno').eq('caso_id',casoId).order('id',{ascending:false})),
    ])
    return {evolucao:e,contatos:c,eventos:[],totalCiclos:1,ultimoDesfecho:null,reaberturaBloqueadaAte:null}
  }
  async function abrir(caso, listaFila = null) {
    if (ocupado) return
    if (Array.isArray(listaFila) && listaFila.length > 0) {
      setFilaAtiva(listaFila.map(x => x.id).filter(Boolean))
    } else if (listaFila === false) {
      setFilaAtiva([])
    }
    setDetalhe({caso,carregando:true})
    setOcupado(true);setErro('')
    try {
      const [hist,origem,ativoRes]=await Promise.all([
        carregarHistoricoCaso(caso.id),
        db.from('casos').select('id,entregador_id,praca,semana_entrada,ultima_semana,motivo,prioridade,prioridade_atual,responsavel_id,aberto,etapa,proximo_contato,visto_em,ultimo_contato_em,ultimo_contato_resultado,ultimo_acesso_em,dados_origem').eq('id',caso.id).maybeSingle(),
        caso.aberto ? Promise.resolve({data:null,error:null}) : db.rpc('caso_aberto_do_entregador',{p_caso_id:caso.id}),
      ])
      if (origem.error && !hist.evolucao.length && !hist.contatos.length && !hist.eventos.length) throw origem.error
      if (!origem.data && !hist.evolucao.length && !hist.contatos.length && !hist.eventos.length) throw Error('O caso não está mais disponível para sua conta.')
      const dadosOrig = origem.data?.dados_origem || caso.dados_origem || {}
      const casoHidratado = origem.data
        ? {
            ...caso,
            ...origem.data,
            dados_origem: dadosOrig,
            nome_entregador: dadosOrig.NomeDriver || caso.nome_entregador,
            canal_preferido: dadosOrig.CanalPreferido || caso.canal_preferido || null,
            destaque: dadosOrig.Destaque ?? caso.destaque,
          }
        : { ...caso, dados_origem: dadosOrig }
      const agora=new Date().toISOString()
      const eraNaoVisto=casoHidratado.responsavel_id===usuario && !casoHidratado.visto_em
      if(central.pronto){
        const {error}=await db.rpc('marcar_caso_visto',{p_id:caso.id})
        if(!error){
          // Atualiza o card no lugar sem recarregar nem mudar a ordem da Lista/Kanban
          setColunas(lista=>lista.map(col=>({
            ...col,
            casos:col.casos.map(item=>item.id===caso.id
              ? {
                  ...item,
                  visto_em:item.visto_em||(item.responsavel_id===usuario?agora:null),
                  ultimo_acesso_em:agora,
                }
              : item),
          })))
          if(eraNaoVisto)central.atualizar()
        }
      }
      let casoAtivoFinal = ativoRes?.error ? null : ativoRes?.data || null
      if (!casoHidratado.aberto && caso.aberto && !casoAtivoFinal) {
        const chk = await db.rpc('caso_aberto_do_entregador',{p_caso_id:caso.id})
        if (!chk.error) casoAtivoFinal = chk.data || null
      }
      setDetalhe(atual=>atual?.caso.id===caso.id
        ? {
            caso:casoHidratado,
            evolucao:hist.evolucao,
            contatos:hist.contatos,
            eventos:hist.eventos,
            totalCiclos:hist.totalCiclos,
            ultimoDesfecho:hist.ultimoDesfecho,
            reaberturaBloqueadaAte:hist.reaberturaBloqueadaAte,
            vistoEm:hist.vistoEm||(casoHidratado.responsavel_id===usuario?agora:casoHidratado.visto_em||null),
            ultimoContatoEm:hist.ultimoContatoEm||casoHidratado.ultimo_contato_em||null,
            ultimoContatoPorNome:hist.ultimoContatoPorNome||null,
            ultimoContatoResultado:hist.ultimoContatoResultado||casoHidratado.ultimo_contato_resultado||null,
            ultimoAcessoEm:agora,
            ultimoAcessoPorNome:perfil?.nome||null,
            casoAtivo:casoAtivoFinal,
          }
        : atual)
    } catch(e) {
      setDetalhe(atual=>atual?.caso.id===caso.id
        ? {caso,erro:traduzirErro(e,'Não foi possível carregar o caso.')}
        : atual)
    } finally {setOcupado(false)}
  }
  async function enviarCasoAtivo(casoAtivo,destinoId,destinoNome) {
    if (ocupado) return
    setOcupado(true);setErro('');setAviso('')
    try {
      const {error}=await db.rpc('distribuir_lote',{
        p_casos:[{id:casoAtivo.id,responsavel_id:casoAtivo.responsavel_id}],
        p_responsavel:destinoId,
        p_titulo:'Reatribuição · '+casoAtivo.id,
      })
      if (error) throw error
      reler(v=>v+1);central.atualizar()
      setAviso('Caso aberto '+casoAtivo.id+' enviado para '+destinoNome+'.')
      const [hist,origem]=await Promise.all([
        carregarHistoricoCaso(casoAtivo.id),
        db.from('casos').select('dados_origem').eq('id',casoAtivo.id).maybeSingle(),
      ])
      if (!origem.error && origem.data) {
        setDetalhe({caso:{...casoAtivo,responsavel_id:destinoId,dados_origem:origem.data.dados_origem},evolucao:hist.evolucao,contatos:hist.contatos,totalCiclos:hist.totalCiclos,casoAtivo:null})
      } else setDetalhe(null)
    } catch(e) {setErro(e.message)}
    finally {setOcupado(false)}
  }
  async function pegarCasoAtivo(casoAtivo) {
    if (ocupado) return
    setOcupado(true);setErro('');setAviso('')
    try {
      const {error}=await db.rpc('pegar_caso_aberto',{p_caso_ativo_id:casoAtivo.id})
      if (error) throw error
      reler(v=>v+1);central.atualizar()
      setAviso('Caso '+casoAtivo.id.slice(0,12)+' adicionado à sua carteira.')
      const [hist,origem]=await Promise.all([
        carregarHistoricoCaso(casoAtivo.id),
        db.from('casos').select('dados_origem').eq('id',casoAtivo.id).maybeSingle(),
      ])
      if (!origem.error && origem.data) {
        setDetalhe({caso:{...casoAtivo,responsavel_id:usuario,dados_origem:origem.data.dados_origem},evolucao:hist.evolucao,contatos:hist.contatos,totalCiclos:hist.totalCiclos,casoAtivo:null})
      } else setDetalhe(null)
    } catch(e) {setErro(traduzirErro(e))}
    finally {setOcupado(false)}
  }

  return <div className={perfil?'crm-shell':'crm-inicial'}>
    {perfil&&<MenuLateral perfil={perfil} acesso={acesso} aba={aba} navegar={navegar} resumo={central.resumo} foto={conta?.user_metadata?.foto_perfil}/>}
    <main className="crm-conteudo">
    <header><div><span className="brand">Retenção de Frota</span><h1>{aba==='Distribuição'?'Distribuir casos':aba==='Organização'?'Demandas e Mover':aba==='Lotes'?'Histórico de lotes':aba==='Novidades'?'Notificações':aba==='Equipes'?'Equipes':aba==='Administração'?'Administração':aba==='Dashboard'&&!podeDashboardEquipe?'Meu resumo':aba}</h1></div><div className="toolbar">{central.resumo?.semana&&<span className={'pill'+(eSemanaParcial(central.resumo.semana)?' badge-media':'')}>Base · {rotuloSemanaBase(central.resumo.semana)}</span>}<button className="abrir-perfil" onClick={()=>navegar('Perfil')} aria-label="Abrir meu perfil"><Avatar foto={conta?.user_metadata?.foto_perfil} nome={perfil?.nome||conta?.user_metadata?.nome}/><span>Meu perfil</span></button></div></header>
    {erro && <p className="erro" role="alert">{erro}</p>}{aviso && <p className="aviso" role="status">{aviso}</p>}
    {desativado && <section className="panel"><h2>Acesso desativado</h2>
      <p>Sua conta foi removida pelo supervisor. Em caso de dúvida, fale com a gestão.</p>
      <button onClick={()=>db.auth.signOut({scope:'local'})}>Sair da conta</button>
    </section>}
    {pendente && <section className="panel"><h2>Conta aguardando aprovação</h2>
      <p>Peça ao supervisor para aprovar seu cadastro em Acessos.</p>
      <button onClick={()=>{setErro('');reverPerfil(v=>v+1)}}>Verificar aprovação</button>
    </section>}
    {aba==='Perfil'&&<PerfilUsuario db={db} usuario={conta} perfil={perfil} acesso={acesso}/>}
    {perfil && <>
      {aba!=='Acessos' && aba!=='Dashboard' && !centralAberta && <section className="panel toolbar filtros-central" aria-label="Filtros">
        {(aba==='Carteira'||aba==='Distribuição') && <>
          <label>Buscar caso, nome, UUID ou motivo<input value={busca} onChange={e=>{setBusca(e.target.value);recorte()}}/></label>
          {!(aba==='Carteira' && modoCarteira==='log') && <>
            <label>Prioridade atual<select value={prioridade} onChange={e=>{setPrioridade(e.target.value);recorte()}}>
              <option value="">Todas</option>{['Alta','Média','Reativação','Monitoramento'].map(p=><option key={p}>{p}</option>)}
            </select></label>
            <label>Etapa<select value={etapaFiltro} onChange={e=>{setEtapaFiltro(e.target.value);recorte()}}>
              <option value="">Todas</option>{Object.entries(aba==='Carteira'?Object.fromEntries(Object.entries(etapas).slice(0,3)):etapas).map(([id,nome])=><option key={id} value={id}>{nome}</option>)}
            </select></label>
          </>}
          {aba==='Carteira' && modoCarteira==='log' && <label>Desfecho<select value={logDesfecho} onChange={e=>{setLogDesfecho(e.target.value);setLogPagina(0)}}>
            <option value="">Todos</option>
            {Object.entries(rotuloDesfecho).map(([id,nome])=><option key={id} value={id}>{nome}</option>)}
          </select></label>}
        </>}
        {!(aba==='Carteira' && modoCarteira==='log') && <>
          <label>Semana de entrada<select value={semana} disabled={!semanasEntrada} onChange={e=>{setSemana(e.target.value);recorte()}}>
            <option value="">{erroSemanas&&!semanasEntrada?'Semanas indisponíveis':semanasEntrada?'Todas':'Carregando semanas…'}</option>
            {semana&&!semanasEntrada?.includes(semana)&&<option value={semana}>{semana}</option>}
            {semanasEntrada?.map(item=><option key={item} value={item}>{item}</option>)}
          </select></label>
          <label>Praça<select value={praca} onChange={e=>{setPraca(e.target.value);recorte()}}><option value="">Todas</option>{praca&&!pracasDisponiveis.includes(praca)&&<option value={praca}>{praca}</option>}{pracasDisponiveis.map(p=><option key={p} value={p}>{p}</option>)}</select></label>
        </>}
        {aba==='Retornos' && <label>Prazo<select value={recorteRetornos} onChange={e=>{setRecorteRetornos(e.target.value);recorte()}}>
          <option value="todos">Todos</option><option value="vencidos">Vencidos</option><option value="hoje">Hoje</option><option value="futuros">Futuros</option>
        </select></label>}
        {supervisor && !(aba==='Carteira' && modoCarteira==='log') && <label>Responsável<select value={filtro} onChange={e=>{const val=e.target.value;setFiltro(val);if(val && val!==usuario)setSoNovos(false);recorte()}}><option value="">Todos</option><option value="livre">Sem responsável</option>{equipe.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}</select></label>}
        <button onClick={()=>{setSemana('');setPraca('');setFiltro('');setBusca('');setPrioridade('');setEtapaFiltro('');setRecorteRetornos('todos');setLogDesfecho('');setSoNovos(false);setSoDestaque(false);setSoSemTentativa(false);setFiltroCanal('');setRecorteLote(null);recorte()}}>Limpar filtros</button>
      </section>}
      {aba==='Carteira'&&recorteLote&&<div className="panel toolbar"><span>Recorte: <b>{recorteLote.titulo}</b></span><button onClick={()=>{setRecorteLote(null);recorte()}}>Ver toda a carteira</button><small>Exibe os casos que você ainda pode acessar.</small></div>}
      {aba==='Carteira'&&modoCarteira==='ativos'&&<div className="toolbar filtros-rapidos">
        {central.pronto&&<label className="filtro-novos"><input type="checkbox" checked={soNovos} onChange={e=>{const checked=e.target.checked;setSoNovos(checked);if(checked)setFiltro('');recorte()}}/> Novos para mim · não abertos ({central.resumo?.novos||0})</label>}
        <label className="filtro-novos filtro-destaque"><input type="checkbox" checked={soDestaque} onChange={e=>{setSoDestaque(e.target.checked);recorte()}}/> Em destaque</label>
        {suportaAtividade&&<label className="filtro-novos"><input type="checkbox" checked={soSemTentativa} onChange={e=>{setSoSemTentativa(e.target.checked);recorte()}}/> Sem tentativa</label>}
        <div className="filtros-canal-rapido" role="group" aria-label="Filtrar por canal confirmado">
          <small>Canal:</small>
          {['WhatsApp','Telegram','Ligação'].map(ch=>{
            const ativo=filtroCanal===ch
            return <button key={ch} type="button" aria-pressed={ativo} className={'chip-canal-filtro'+(ativo?' ativo':'')} onClick={()=>{setFiltroCanal(ativo?'':ch);recorte()}}>{ch}</button>
          })}
        </div>
      </div>}
      {aba==='Carteira' && <div className="carteira-controles">
        <div className="toolbar visualizacao sem-margem-baixo" aria-label="Recorte da carteira">
          <button type="button" aria-pressed={modoCarteira==='ativos'} onClick={()=>{setModoCarteira('ativos');recorte()}}>Ativos</button>
          <button type="button" aria-pressed={modoCarteira==='log'} onClick={()=>{setModoCarteira('log');recorte()}}>Log (encerrados)</button>
        </div>
        {modoCarteira==='ativos' && <div className="toolbar visualizacao sem-margem-baixo" aria-label="Visualização da carteira">
          {['lista','kanban'].map(v=><button key={v} aria-pressed={visao===v} onClick={()=>{setVisao(v);recorte()}}>{v==='lista'?'Lista':'Kanban'}</button>)}
        </div>}
      </div>}
      {!centralAberta && carregando && exibidas.length>0 && <span className="atualizacao-discreta" role="status">Atualizando dados…</span>}
      {aba==='Perfil'?null:aba==='Administração'&&eAdminGeral?<PainelRBAC db={db} usuario={usuario} eAdminGeral={true} podeGerirEquipes={true} versaoExterna={versao} atualizado={()=>reler(v=>v+1)}/>:aba==='Equipes'&&podeGerirEquipes?<PainelRBAC db={db} usuario={usuario} eAdminGeral={false} podeGerirEquipes={true} versaoExterna={versao} atualizado={()=>reler(v=>v+1)}/>:aba==='Minha equipe'&&podeMinhaEquipe?<MinhaEquipe db={db} usuario={usuario} versao={versao} abrir={abrir} pracas={pracasDisponiveis}/>:aba==='Meu dia'?<MeuDia db={db} versao={versao} abrir={abrir}/>:aba==='Novos entregadores'?<NovosEntregadores db={db} versaoExterna={versao}/>:aba==='Organização'&&podeOrganizacao?<EspacoAdmin db={db} equipe={equipe} versao={versao} abrir={abrir} concluido={()=>reler(v=>v+1)} podeMoverMassa={podeMoverMassa} podeDemandas={podeDemandas} pracas={pracasDisponiveis}/>:aba==='Dashboard'&&!podeDashboardEquipe?<PainelColaborador db={db} perfil={perfil} versao={versao} abrirCaso={abrir} abrirLog={abrirLog} irParaNovos={()=>navegar('Novos entregadores')}/>:centralAberta ? (!central.pronto?<CentralPendente central={central}/>:aba==='Distribuição'&&podeDistribuir?<Distribuicao db={db} responsavelInicial={responsavelGestao} abrir={abrir} concluido={()=>reler(v=>v+1)} pracas={pracasDisponiveis}/>:aba==='Novidades'?<Novidades db={db} tick={central.tick} atualizar={central.atualizar} abrirRecorte={abrirRecorte} abrirLog={abrirLog}/>:aba==='Lotes'&&podeLotes?<HistoricoLotes db={db} tick={central.tick} atualizar={central.atualizar} abrirRecorte={abrirRecorte} podeRemoverLote={tem('lotes.remover_historico')??supervisor}/>:<section className="panel"><p>Seu cargo não possui acesso a esta área.</p></section>) :
      aba!=='Dashboard' && carregando && exibidas.length===0 ? <p role="status">Carregando carteira…</p> :
        aba==='Acessos' && podeAcessos ? <>{podeAprovar&&<section className="panel"><h2>Cadastros aguardando aprovação</h2>
          {pedidos.length===0 && <p>Nenhum cadastro com e-mail confirmado aguardando aprovação.</p>}
          {pedidos.map(p=><article className="toolbar" key={p.id}><span><b>{p.nome}</b><small className="block">{p.email}</small></span>
            <button disabled={ocupado} onClick={()=>setPedidoAprovar(p)}>Aprovar colaborador</button>
          </article>)}
        </section>}<DialogoConfirmacao
          aberto={!!pedidoAprovar}
          titulo="Aprovar colaborador"
          descricao={pedidoAprovar ? 'Liberar o acesso de '+pedidoAprovar.email+' como colaborador?' : ''}
          textoConfirmar="Aprovar acesso"
          ocupado={ocupado}
          onCancelar={()=>setPedidoAprovar(null)}
          onConfirmar={()=>{const p=pedidoAprovar;setPedidoAprovar(null);salvar('aprovar_colaborador',{p_id:p.id},'Acesso liberado.')}}
        /><UsuariosAprovados db={db} usuario={usuario} versao={versao} ocupado={ocupado}
          eAdminGeral={eAdminGeral} podeGerirPapeis={podeGerirPapeis} podeDesativar={podeDesativar}
          alterar={(p,papel)=>salvar('alterar_papel_colaborador',{p_id:p.id,p_papel:papel,p_papel_atual:p.papel},'Cargo atualizado.')}
          remover={(p,liberar)=>salvar('desativar_colaborador',{p_id:p.id,p_liberar_casos:liberar},'Conta de '+p.nome+' removida.')}
          reativar={p=>salvar('reativar_colaborador',{p_id:p.id},'Acesso de '+p.nome+' reativado.')}/></> :
        aba==='Retornos' ? <section className="panel"><h2>Retornos programados</h2>
          {exibidas.length===0 ? <div className="estado-vazio"><p>{erro ? 'Não foi possível carregar os retornos programados.' : 'Nenhum retorno disponível para este recorte.'}</p><button type="button" onClick={()=>{setErro('');reler(v=>v+1)}}>Tentar novamente</button></div> :
          exibidas.map(c=><div className="table" key={c.etapa}><table><thead><tr><th>Caso / entregador</th><th>Prazo</th><th>Situação</th><th>Praça</th><th>Motivo</th></tr></thead>
          <tbody>{c.casos.map(item=><tr key={item.id} className="caso-linha" onClick={()=>abrir(item,c.casos)}><th scope="row"><button className="caso-link" disabled={ocupado} onClick={e=>{e.stopPropagation();abrir(item,c.casos)}}>{item.id.slice(0,12)}</button>{item.nome_entregador&&<small className="block">{item.nome_entregador}</small>}</th>
            <td>{dataBR(item.proximo_contato)}</td><td><Badge valor={item.proximo_contato<hoje()?'Vencido':item.proximo_contato===hoje()?'Hoje':'Agendado'}/></td>
            <td>{item.praca}</td><td>{item.motivo}</td></tr>)}</tbody></table>
          <Paginacao coluna={c} mudar={p=>setPaginas({retornos:p})}/></div>)}
        </section> :
        aba==='Dashboard' ? <>
          <PainelAtendimentos db={db} versao={versao} equipe={equipe} abrir={abrir} abrirLog={abrirLog} pracas={pracasDisponiveis}
            verCarteira={id=>{setRecorteLote(null);setSoNovos(false);setSoDestaque(false);setFiltro(id);setAba('Carteira');recorte()}}
            gerenciar={id=>{navegar('Distribuição');setResponsavelGestao(id)}}
            irParaNovos={()=>navegar('Novos entregadores')}/>
          <details className="panel detalhes-admin" open={abrirDetalhesDash} onToggle={e=>setAbrirDetalhesDash(e.currentTarget.open)}>
            <summary>Ver detalhamento por etapa e histórico semanal de prioridades</summary>
            <div className="detalhes-admin-corpo">
              <div className="toolbar filtros-central">
                <label>Semana de entrada<select value={semana} disabled={!semanasEntrada} onChange={e=>{setSemana(e.target.value);recorte()}}>
                  <option value="">{erroSemanas&&!semanasEntrada?'Semanas indisponíveis':semanasEntrada?'Todas':'Carregando…'}</option>
                  {semana&&!semanasEntrada?.includes(semana)&&<option value={semana}>{semana}</option>}
                  {semanasEntrada?.map(item=><option key={item} value={item}>{item}</option>)}
                </select></label>
                <label>Praça<select value={praca} onChange={e=>{setPraca(e.target.value);recorte()}}><option value="">Todas</option>{praca&&!pracasDisponiveis.includes(praca)&&<option value={praca}>{praca}</option>}{pracasDisponiveis.map(p=><option key={p} value={p}>{p}</option>)}</select></label>
                <label>Responsável<select value={filtro} onChange={e=>{setFiltro(e.target.value);recorte()}}><option value="">Todos</option><option value="livre">Sem responsável</option>{equipe.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}</select></label>
                <label>Visão<select value={modoLinha} onChange={e=>setModoLinha(e.target.value)}><option value="evolucao">Evolução dos casos</option><option value="entrada">Novos casos</option></select></label>
              </div>
              <h3>Em aberto · carteira ativa{filtro && ' · '+(equipe.find(c=>c.id===filtro)?.nome||'Sem responsável')}</h3>
              {carregando && exibidas.length===0 && <p role="status">Carregando etapas…</p>}
              <div className="cards">{exibidas.filter(c=>etapasAbertas.includes(c.etapa)).map(c=><article key={c.etapa}>
                <small>{etapas[c.etapa]}</small><strong>{c.total}</strong>
                <progress value={c.total} max={Math.max(1,exibidas.filter(x=>etapasAbertas.includes(x.etapa)).reduce((n,l)=>n+l.total,0))} aria-label={etapas[c.etapa]}/>
              </article>)}</div>
              <h3>Log · encerrados e recuperados{filtro && ' · '+(equipe.find(c=>c.id===filtro)?.nome||'Sem responsável')}</h3>
              <div className="cards">{exibidas.filter(c=>!etapasAbertas.includes(c.etapa)).map(c=><article key={c.etapa}>
                <small>{etapas[c.etapa]}</small><strong>{c.total}</strong>
                <progress value={c.total} max={Math.max(1,exibidas.filter(x=>!etapasAbertas.includes(x.etapa)).reduce((n,l)=>n+l.total,0))} aria-label={etapas[c.etapa]}/>
              </article>)}</div>
              <h3>Prioridades por semana</h3>
              {erroLinha?<p role="alert">{erroLinha}</p>:linha===null?<p role="status">Carregando histórico…</p>:linha.length===0?<p>Sem registros no recorte.</p>:
              <div className="table"><table><thead><tr>{['Semana','Alta','Média','Monitoramento','Reativação',...(linha.some(([,g])=>g.outros)?['Outras']:[])].map(t=><th scope="col" key={t}>{t}</th>)}</tr></thead>
                <tbody>{linha.map(([s,g])=><tr key={s}><th scope="row">{s}</th>{['alta','media','monitoramento','reativacao',...(linha.some(([,v])=>v.outros)?['outros']:[])].map(k=><td key={k}>{g[k].toLocaleString('pt-BR')}</td>)}</tr>)}</tbody>
              </table></div>}
            </div>
          </details>
        </> :
        modoCarteira==='log' ? <section className="panel"><h2>Log de casos encerrados e saídas</h2>
          <p className="admin-sub espaco-abaixo-12">Histórico em modo leitura dos casos que já saíram da carteira ativa (por atendimento, 1 semana fechada em Monitoramento ou ausência da base).</p>
          {logErro ? <div className="estado-vazio"><p className="erro" role="alert">{logErro}</p><button type="button" onClick={()=>reler(v=>v+1)}>Tentar novamente</button></div> :
          logCarregando && !logDados.itens.length ? <p role="status">Carregando log…</p> :
          !logDados.itens.length ? <p className="sem-registro">Nenhum caso no log para este filtro.</p> :
          <div className="table"><table className="carteira-lista"><thead><tr>
            {['Caso / entregador','Desfecho','Fechado por','Quando','Última semana','Praça','Contatos','Quarentena'].map(t=><th scope="col" key={t}>{t}</th>)}
          </tr></thead><tbody>{logDados.itens.map(item=><tr key={item.id} className="caso-linha" onClick={()=>abrir(item)}>
            <th scope="row"><button className="caso-link" disabled={ocupado} onClick={e=>{e.stopPropagation();abrir(item)}}>{item.id.slice(0,12)}</button>{item.nome_entregador&&<small className="block">{item.nome_entregador}</small>}</th>
            <td><span className={'badge badge-desfecho-'+(item.ultimo_desfecho||'outro')}>{rotuloDesfecho[item.ultimo_desfecho]||etapas[item.etapa]||'Encerrado'}</span>{item.motivo_fechamento&&<small className="block">{item.motivo_fechamento}</small>}</td>
            <td>{item.fechado_por_nome||'—'}</td>
            <td>{item.fechado_em?new Date(item.fechado_em).toLocaleDateString('pt-BR'):'—'}</td>
            <td>{item.ultima_semana||'—'}</td>
            <td>{item.praca}</td>
            <td>{item.total_contatos||0}</td>
            <td>{item.reabertura_bloqueada_ate?'Até '+dataBR(item.reabertura_bloqueada_ate):'—'}</td>
          </tr>)}</tbody></table>
          <Paginacao coluna={{pagina:logPagina,limite:logDados.limite||20,total:logDados.total||0}} mudar={setLogPagina}/></div>}
        </section> :
        visao==='lista' ? <section className="panel"><h2>Carteira de acompanhamento</h2>
          {exibidas.length===0 ? <div className="estado-vazio"><p>{erro ? 'Não foi possível carregar a carteira.' : 'Nenhum caso disponível para este recorte.'}</p><button type="button" onClick={()=>{setErro('');reler(v=>v+1)}}>Tentar novamente</button></div> :
          exibidas.map(c=><div className="table" key={c.etapa}><table className="carteira-lista"><thead><tr>
            {['Caso / entregador','Entrada','Praça / subpraça','Motivo de entrada','Prioridade atual','Etapa','Responsável','Visualização','Últ. contato','Últ. abertura','Retorno'].map(t=><th scope="col" key={t}>{t}</th>)}
          </tr></thead><tbody>{c.casos.map(item=>{
            const atual=item.evolucao_semanal?.[0]
            const tendencia=tendenciaSemanal(item.evolucao_semanal)
            const destacado=emDestaque(item)
            const nome=equipe.find(p=>p.id===item.responsavel_id)?.nome || (item.responsavel_id===usuario?perfil.nome:item.responsavel_id?'Atribuído':'Sem responsável')
            return <tr key={item.id} className={'caso-linha'+(destacado?' tendencia-linha-destaque':tendencia?' tendencia-linha-'+tendencia:'')} onClick={()=>abrir(item,c.casos)}><th scope="row"><button className="caso-link" disabled={ocupado} onClick={e=>{e.stopPropagation();abrir(item,c.casos)}}>{item.id.slice(0,12)}</button>{item.nome_entregador&&<small className="block">{item.nome_entregador}</small>}{destacado&&<span className="badge badge-destaque">Destaque</span>}{tendencia&&<span className={'badge badge-tendencia-'+tendencia}>{tendencia==='melhora'?'Melhora':'Piora'}</span>}</th>
              <td>{item.semana_entrada}</td><td>{item.praca}{item.subpraca && <small className="block">{item.subpraca}</small>}</td><td>{item.motivo}</td>
              <td><Badge valor={item.prioridade_atual||atual?.prioridade||item.prioridade}/></td><td><Badge valor={etapas[item.etapa]}/>{item.canal_preferido&&<> <BadgeCanal canal={item.canal_preferido}/></>}</td><td>{nome}</td>
              <td>{item.visto_em?<span className="badge badge-lido"><Eye size={12} strokeWidth={1.5} aria-hidden="true"/> Visualizado</span>:item.responsavel_id?<span className="badge badge-nao-lido"><EyeOff size={12} strokeWidth={1.5} aria-hidden="true"/> Não visualizado</span>:<small className="texto-suave">—</small>}</td>
              <td>{item.ultimo_contato_em?dataCurta(item.ultimo_contato_em):<small className="texto-suave">Sem contato</small>}</td>
              <td>{ultimaAberturaEfetiva(item)?dataHoraCurta(ultimaAberturaEfetiva(item)):<small className="texto-suave">Nunca aberto</small>}</td>
              <td>{dataBR(item.proximo_contato)}</td>
            </tr>
          })}</tbody></table><Paginacao coluna={c} mudar={p=>setPaginas({lista:p})}/></div>)}
        </section> :
        exibidas.length===0 ? <section className="panel"><div className="estado-vazio"><p>{erro ? 'Não foi possível carregar o Kanban da carteira.' : 'Nenhum caso disponível para este recorte.'}</p><button type="button" onClick={()=>{setErro('');reler(v=>v+1)}}>Tentar novamente</button></div></section> :
        <Kanban colunas={exibidas} ocupado={ocupado||carregando} abrir={abrir}
          nomeResponsavel={id=>equipe.find(p=>p.id===id)?.nome || (id===usuario?perfil.nome:id?'Atribuído':'Sem responsável')}
          mover={(id,etapa)=>salvar('mover_caso',{p_id:id,p_etapa:etapa},'Etapa atualizada.')}
          mudarPagina={(etapa,pagina)=>setPaginas(anterior=>({...anterior,[etapa]:pagina}))}/>}
      {detalhe && <PainelCaso
        fechar={()=>setDetalhe(null)}
        posicaoFila={indiceFila >= 0 && filaAtiva.length > 1 ? { atual: indiceFila + 1, total: filaAtiva.length } : null}
        irAnterior={anteriorFilaId ? ()=>abrir(localizarOuCriarCasoFila(anteriorFilaId)) : null}
        irProximo={proximoFilaId ? ()=>abrir(localizarOuCriarCasoFila(proximoFilaId)) : null}
        ocupado={ocupado}
      >
        {erro && <p className="erro" role="alert">{erro}</p>}
        {detalhe.carregando || detalhe.erro
          ? <section className="panel" aria-busy={!!detalhe.carregando}>
              <h2>Caso {detalhe.caso.id}</h2>
              {detalhe.carregando ? <p role="status">Carregando prontuário e histórico…</p> :
                <><p role="alert">{detalhe.erro}</p><button onClick={()=>abrir(detalhe.caso)}>Tentar novamente</button></>}
            </section>
          : <Detalhe {...detalhe} ocupado={ocupado} supervisor={supervisor} equipe={equipe} salvar={salvar} alternarDestaque={alternarDestaque} atualizarContato={atualizarContatoDriver} definirCanal={definirCanalPreferido} abrirOutro={abrir} enviarCasoAtivo={enviarCasoAtivo} pegarCasoAtivo={pegarCasoAtivo}
              temProximoFila={!!proximoFilaId}
              podeEditar={podeAtender && (detalhe.caso.responsavel_id===usuario || escopo==='todos' || (escopo==='equipe' && membrosEquipeIds.includes(detalhe.caso.responsavel_id)))}/>}
      </PainelCaso>}
    </>}
  </main></div>
}

function PainelCaso({fechar,posicaoFila,irAnterior,irProximo,ocupado,children}) {
  const ref=useRef(null)
  useEffect(()=>{
    const dialog=ref.current
    dialog.showModal()
    return ()=>dialog.close()
  },[])
  return <dialog ref={ref} className="painel-caso" aria-labelledby="painel-caso-titulo"
    onCancel={e=>{e.preventDefault();fechar()}}
    onClick={e=>{if(e.target===e.currentTarget)fechar()}}>
    <div className="painel-caso-conteudo">
      <header>
        <h2 id="painel-caso-titulo">Prontuário de retenção</h2>
        <div className="toolbar">
          {posicaoFila && (
            <div className="fila-nav-strip" role="group" aria-label="Navegação na fila">
              <button type="button" disabled={ocupado || !irAnterior} onClick={irAnterior} title="Caso anterior da fila">
                <ArrowLeft size={14} strokeWidth={1.5} aria-hidden="true"/> Anterior
              </button>
              <small>{posicaoFila.atual} / {posicaoFila.total}</small>
              <button type="button" disabled={ocupado || !irProximo} onClick={irProximo} title="Próximo caso da fila">
                Próximo <ArrowRight size={14} strokeWidth={1.5} aria-hidden="true"/>
              </button>
            </div>
          )}
          <button type="button" onClick={fechar} aria-label="Fechar atendimento">Fechar</button>
        </div>
      </header>
      {children}
    </div>
  </dialog>
}

function Kanban({colunas,ocupado,abrir,nomeResponsavel,mover,mudarPagina}) {
  const [arrastado,setArrastado]=useState(null)
  const [alvo,setAlvo]=useState('')
  function limpar() { setArrastado(null);setAlvo('') }
  return <section aria-label="Carteira em Kanban" className="kanban">{colunas.map(c=>{
    const ehColMonitoramento=c.etapa==='monitoramento'
    const podeReceber=!ocupado && arrastado && !ehColMonitoramento && etapasAbertas.includes(c.etapa) && arrastado.etapa!==c.etapa
    return <section key={c.etapa} className={'kanban-col coluna-'+c.etapa+(alvo===c.etapa?' recebendo':'')}
      onDragOver={e=>{if(podeReceber){e.preventDefault();e.dataTransfer.dropEffect='move';setAlvo(c.etapa)}}}
      onDragLeave={e=>{if(!e.currentTarget.contains(e.relatedTarget))setAlvo('')}}
      onDrop={e=>{
        if(!podeReceber)return
        e.preventDefault()
        mover(arrastado.id,c.etapa)
        limpar()
      }}>
      <header className="kanban-col-header"><h2>{colunasKanban[c.etapa]||etapas[c.etapa]}</h2><small>{c.total}</small></header>
      <div className="kanban-col-body">
        {ehColMonitoramento && c.casos.length>0 && <small className="kanban-col-nota">Em recuperação e histórico insuficiente · saída automática após 1 sem. fechada</small>}
        {c.casos.map(item=>{
          const tendencia=tendenciaSemanal(item.evolucao_semanal)
          const destacado=emDestaque(item)
          const prio=item.prioridade_atual||item.prioridade||'—'
          const prioChave=normalize(prio).replace(/[^a-z0-9]+/g,'-')
          const responsavel=nomeResponsavel(item.responsavel_id)
          const semDono=responsavel==='Sem responsável'
          const prazoSituacao=item.proximo_contato?(item.proximo_contato<hoje()?'vencido':item.proximo_contato===hoje()?'hoje':'agendado'):''
          const lido=!!item.visto_em
          const naoVisto=!!item.responsavel_id && !lido
          return <article key={item.id} className={'kanban-card'+(naoVisto?' nao-visto':'')+(ehColMonitoramento?' card-monitoramento':'')}
            data-arrastando={arrastado?.id===item.id}
            draggable={!ocupado && !ehColMonitoramento}
            onClick={()=>{if(!ocupado)abrir(item,c.casos)}}
            onDragStart={e=>{
              if(ehColMonitoramento){e.preventDefault();return}
              e.dataTransfer.effectAllowed='move'
              e.dataTransfer.setData('text/plain',item.id)
              setArrastado({id:item.id,etapa:item.etapa})
            }} onDragEnd={limpar}>
            <div className="kanban-card-topo">
              <button type="button" className="kanban-abrir kanban-caso-id" disabled={ocupado} onClick={e=>{e.stopPropagation();abrir(item,c.casos)}} aria-label={'Abrir caso '+item.id}>{item.id.slice(0,12)}</button>
              <div className="kanban-card-flags">
                {destacado&&<span className="badge badge-destaque">Destaque</span>}
                {tendencia&&<span className={'badge badge-tendencia-'+tendencia}>{tendencia==='melhora'?'Melhora':'Piora'}</span>}
                {lido?<span className="badge badge-lido" title="Visualizado pelo responsável"><Eye size={12} strokeWidth={1.5} aria-hidden="true"/> Visto</span>:item.responsavel_id?<span className="badge badge-nao-lido" title="Ainda não visualizado"><EyeOff size={12} strokeWidth={1.5} aria-hidden="true"/> Não visto</span>:null}
              </div>
            </div>
            <h3 className="kanban-card-titulo" title={item.nome_entregador || item.motivo}>{item.nome_entregador || item.motivo || 'Sem sinalização'}</h3>
            <p className="kanban-motivo" title={(item.nome_entregador?item.motivo+' · ':'')+item.praca}>{item.nome_entregador ? item.motivo+' · '+item.praca : item.praca}</p>
            <div className="kanban-tags">
              <span className="kanban-tag" title="Prioridade atual"><span className={'kanban-tag-bar bar-'+prioChave}/>{prio==='Media'?'Média':prio==='Reativacao'?'Reativação':prio}</span>
              {ehColMonitoramento && <span className="kanban-tag">{etapas[item.etapa]}</span>}
              <span className="kanban-tag" title="Semana de atualização">{item.ultima_semana||item.semana_entrada}</span>
              {item.canal_preferido && <BadgeCanal canal={item.canal_preferido}/>}
              {item.proximo_contato && <span className={'kanban-tag kanban-tag-prazo prazo-'+prazoSituacao} title="Próximo contato"><Calendar size={12} strokeWidth={1.5} aria-hidden="true"/>{dataBR(item.proximo_contato).slice(0,5)}</span>}
            </div>
            <div className="kanban-atividade">
              <span className="kanban-atividade-item" title="Último contato"><MessageCircle size={12} strokeWidth={1.5} aria-hidden="true"/>{item.ultimo_contato_em?'Cont.: '+dataCurta(item.ultimo_contato_em):'Sem contato'}</span>
              <span className="kanban-atividade-item" title="Última abertura do chat"><Clock size={12} strokeWidth={1.5} aria-hidden="true"/>{ultimaAberturaEfetiva(item)?'Aberto: '+dataHoraCurta(ultimaAberturaEfetiva(item)):'Nunca aberto'}</span>
            </div>
            <footer className="kanban-rodape">
              <span className={'kanban-dono'+(semDono?' sem-dono':'')} title={responsavel}><User size={14} strokeWidth={1.5} aria-hidden="true"/><span>{responsavel}</span></span>
              <small className="kanban-entrada">Ent. {item.semana_entrada.replace(/^\d{4}-/,'')}</small>
            </footer>
          </article>
        })}
        <Paginacao coluna={c} mudar={p=>mudarPagina(c.etapa,p)}/>
      </div>
    </section>
  })}</section>
}

function Paginacao({coluna,mudar}) {
  if (!coluna.total) return <p>Nenhum caso.</p>
  const limite=coluna.limite
  if (coluna.total<=limite) return null
  return <div className="toolbar">
    <button disabled={!coluna.pagina} onClick={()=>mudar(coluna.pagina-1)}>Anterior</button>
    <small>{coluna.pagina+1} de {Math.ceil(coluna.total/limite)}</small>
    <button disabled={(coluna.pagina+1)*limite>=coluna.total} onClick={()=>mudar(coluna.pagina+1)}>Próxima</button>
  </div>
}

function Detalhe({caso,contatos,evolucao,eventos=[],totalCiclos,ultimoDesfecho,reaberturaBloqueadaAte,vistoEm,ultimoContatoEm,ultimoContatoPorNome,ultimoContatoResultado,ultimoAcessoEm,ultimoAcessoPorNome,casoAtivo,ocupado,supervisor,equipe,salvar,alternarDestaque,atualizarContato,definirCanal,abrirOutro,enviarCasoAtivo,pegarCasoAtivo,podeEditar=true,temProximoFila=false}) {
  const origem=caso.dados_origem || {}
  const ultima=evolucao[0]
  const tendencia=tendenciaSemanal(evolucao)
  const destacado=emDestaque(caso)
  const ind=ultima?.indicadores
  const prioExibida=caso.prioridade_atual || ultima?.prioridade || caso.prioridade || ''
  const prioSlug=normalize(prioExibida).replace(/[^a-z0-9]+/g,'-')

  const [abaCockpit,setAbaCockpit]=useState('historico')
  const [copiaNumero,setCopiaNumero]=useState('')
  const [copiaRoteiro,setCopiaRoteiro]=useState(false)
  const [editandoTel,setEditandoTel]=useState(false)
  const [novoTel,setNovoTel]=useState('')

  const canalPadrao=origem.CanalPreferido || contatos[0]?.canal || 'WhatsApp'
  const etapaPadrao=!caso.aberto || caso.etapa==='novo' ? 'em_contato' : caso.etapa
  const [canalForm,setCanalForm]=useState(canalPadrao)
  const [resultadoForm,setResultadoForm]=useState('Respondeu')
  const [topicoForm,setTopicoForm]=useState('')
  const [etapaForm,setEtapaForm]=useState(etapaPadrao)
  const [acao,setAcao]=useState('manter')
  const [dataRetorno,setDataRetorno]=useState('')
  const [obsForm,setObsForm]=useState('')
  const avancarRef=useRef(false)

  useEffect(()=>{
    setCanalForm(origem.CanalPreferido || contatos[0]?.canal || 'WhatsApp')
  },[caso.id,origem.CanalPreferido])

  useEffect(()=>{
    setResultadoForm('Respondeu')
    setTopicoForm('')
    setEtapaForm(!caso.aberto || caso.etapa==='novo' ? 'em_contato' : caso.etapa)
    setAcao('manter')
    setDataRetorno('')
    setObsForm('')
    setCopiaNumero('')
    setCopiaRoteiro(false)
    setEditandoTel(false)
  },[caso.id,caso.etapa,caso.aberto])

  const celManual=origem.CelularManual || ''
  const celBase=ind?.dados_origem?.Celular || origem.Celular || ''
  const celEfetivo=celManual || celBase
  const telLocal=normalizarTelefoneBR(celEfetivo)
  const telefone=telLocal?'55'+telLocal:''
  const celBaseFmt=celBase?formatarTelefoneBR(celBase):''
  const nomeExibicao=origem.NomeDriver || caso.nome_entregador || ''
  const motivoExibicao=ind?.motivo || caso.motivo || ''
  const recente=normalize(motivoExibicao)
  const pergunta=recente.includes('inativ')?'O que impediu você de operar e quando conseguiria voltar?':
    recente.includes('queda')?'O que mudou na sua disponibilidade ou na região onde você opera?':'O que ajudaria você a retomar ou manter a operação?'
  const roteiroWhats=gerarRoteiroWhatsApp(nomeExibicao,motivoExibicao,prioExibida)

  const diaHoje=hoje()
  const atalhosData=[
    ['Amanhã',somarDiasISO(diaHoje,1)],
    ['+2 dias',somarDiasISO(diaHoje,2)],
    ['+3 dias',somarDiasISO(diaHoje,3)],
    ['Próx. seg',proximaSegundaISO(diaHoje)],
  ]
  const temRetornoVencidoOuHoje=Boolean(caso.aberto && caso.proximo_contato && caso.proximo_contato<=diaHoje)

  function mudarResultado(val) {
    setResultadoForm(val)
    if (val==='Solicitou retorno') {
      setEtapaForm('aguardando')
      setAcao('agendar')
      if (!dataRetorno) setDataRetorno(somarDiasISO(diaHoje,1))
    } else if (val==='Número inválido' || val==='Recusou') {
      setEtapaForm('encerrado')
      setAcao('concluir')
    } else if (val==='Sem resposta') {
      if (['encerrado','recuperado','novo'].includes(etapaForm)) setEtapaForm('em_contato')
      if (acao==='concluir') setAcao('manter')
    } else {
      if (['encerrado','recuperado','novo'].includes(etapaForm)) setEtapaForm('em_contato')
      if (acao==='concluir') setAcao('manter')
    }
  }

  function mudarEtapa(val) {
    setEtapaForm(val)
    if (val==='encerrado' || val==='recuperado') {
      setAcao('concluir')
    } else if (val==='aguardando' && acao!=='agendar') {
      setAcao('agendar')
      if (!dataRetorno) setDataRetorno(somarDiasISO(diaHoje,1))
    }
  }

  async function copiarNumero(){
    try{
      await navigator.clipboard.writeText('+'+telefone)
      setCopiaNumero('Número copiado.')
    }catch{
      setCopiaNumero('Copie manualmente: +'+telefone)
    }
  }
  async function copiarMensagemSugerida(){
    try{
      await navigator.clipboard.writeText(roteiroWhats)
      setCopiaRoteiro(true)
      setTimeout(()=>setCopiaRoteiro(false),2500)
    }catch{}
  }
  async function salvarTelefone(e){
    e.preventDefault()
    if(!atualizarContato)return
    const ok=await atualizarContato(caso,novoTel)
    if(ok)setEditandoTel(false)
  }

  let dicaConsequencia = ''
  let dicaTipo = 'alerta'
  if (etapaForm==='encerrado' && resultadoForm==='Número inválido') {
    dicaConsequencia = 'Encerrar como Número inválido libera a carteira e ativa quarentena automática de 30 dias (destrava se o telefone mudar).'
  } else if (etapaForm==='encerrado' && resultadoForm==='Recusou') {
    dicaConsequencia = 'Encerrar como Recusou libera a carteira e ativa quarentena automática de 60 dias.'
  } else if ((resultadoForm==='Número inválido' || resultadoForm==='Recusou') && etapaForm!=='encerrado') {
    dicaConsequencia = `Atenção: o caso continuará aberto em "${etapas[etapaForm]}" sem ativar quarentena. Mude Etapa para Encerrados se quiser concluir.`
  } else if (resultadoForm==='Retornou à operação' && etapaForm!=='recuperado') {
    dicaTipo = 'info'
    dicaConsequencia = 'Dica: manter aberto permite confirmar a volta na próxima semana do Power BI; ou mude Etapa para Recuperados para concluir agora.'
  } else if (temRetornoVencidoOuHoje && acao==='manter' && !['encerrado','recuperado'].includes(etapaForm)) {
    dicaTipo = 'info'
    dicaConsequencia = 'O retorno agendado de hoje/vencido será dado como cumprido ao salvar em Manter. Se precisar ligar outro dia, escolha Agendar.'
  }

  return <div className="cockpit-shell">
    <section className={'cockpit-hero prio-'+prioSlug}>
      <div className="diagnostico-topo">
        <small>{caso.id} · Entrada {caso.semana_entrada}{caso.ultima_semana ? ' · Base '+rotuloSemanaBase(caso.ultima_semana) : ''}{caso.praca ? ' · '+caso.praca : ''}{origem['Subpraça Principal'] ? ' ('+origem['Subpraça Principal']+')' : ''}</small>
        {podeEditar && <button type="button" className={'btn-destaque'+(destacado?' ativo':'')} disabled={ocupado} onClick={()=>alternarDestaque(caso)}>
          <Star size={14} strokeWidth={1.5} fill={destacado?'currentColor':'none'} aria-hidden="true"/>
          {destacado?'Em destaque':'Destacar entregador'}
        </button>}
      </div>
      {!podeEditar && <p className="aviso-leitura-equipe">Visualização da equipe (somente leitura) — apenas o responsável, o líder da equipe ou a supervisão podem registrar atendimento neste caso.</p>}
      <h2>{nomeExibicao || motivoExibicao || caso.id}</h2>
      {nomeExibicao && motivoExibicao && <p className="cockpit-motivo">{motivoExibicao}</p>}
      <div className="cockpit-badges">
        <Badge valor={prioExibida}/>
        <Badge valor={etapas[caso.etapa]}/>
        {origem.CanalPreferido && <BadgeCanal canal={origem.CanalPreferido} prefixo="Deu certo: "/>}
        {ultimoDesfecho && <span className={'badge badge-desfecho-'+ultimoDesfecho}>{rotuloDesfecho[ultimoDesfecho]||ultimoDesfecho}</span>}
        {destacado && <span className="badge badge-destaque">Em destaque</span>}
        {tendencia && <span className={'badge badge-tendencia-'+tendencia}>{tendencia==='melhora'?'Melhora na última semana':'Piora na última semana'}</span>}
        {Number(ind?.semanas_inativo)>0 && <span className="badge">{indicador(ind.semanas_inativo,'semanas_inativo')} sem. sem produção</span>}
        {caso.proximo_contato && <span className={'badge '+(caso.proximo_contato<diaHoje?'badge-vencido':caso.proximo_contato===diaHoje?'badge-hoje':'badge-agendado')}>Retorno: {dataBR(caso.proximo_contato)}</span>}
      </div>
      {!caso.aberto && reaberturaBloqueadaAte && <p className="texto-suave">Quarentena contra reabertura automática até <b>{dataBR(reaberturaBloqueadaAte)}</b>.</p>}

      <div className="cockpit-dock">
        {!editandoTel ? (
          <div className="cockpit-dock-linha">
            <div className="cockpit-tel-bloco">
              <span className="cockpit-tel-numero">{celEfetivo ? formatarTelefoneBR(celEfetivo) : 'Sem telefone cadastrado'}</span>
              {celManual && <small className="texto-suave">Editado{origem.CelularManualPorNome ? ' por '+origem.CelularManualPorNome : ''}{celBaseFmt && normalizarTelefoneBR(celBase)!==normalizarTelefoneBR(celManual) ? ' · base: '+celBaseFmt : ''}</small>}
              {podeEditar && atualizarContato && (
                <button type="button" className="btn-contato-editar" disabled={ocupado} onClick={()=>{setNovoTel(celEfetivo?formatarTelefoneBR(celEfetivo):'');setEditandoTel(true)}}>
                  {celEfetivo ? 'Alterar nº' : 'Adicionar nº'}
                </button>
              )}
            </div>
            {telefone && (
              <div className="toolbar">
                <a className="whatsapp roteiro" href={'https://wa.me/'+telefone+'?text='+encodeURIComponent(roteiroWhats)} target="_blank" rel="noreferrer" title="Abre o WhatsApp já com saudação personalizada para o motivo do entregador">WhatsApp c/ roteiro</a>
                <a className="whatsapp" href={'https://wa.me/'+telefone} target="_blank" rel="noreferrer">WhatsApp vazio</a>
                <a className="telegram" href={'https://t.me/+'+telefone} target="_blank" rel="noreferrer">Telegram</a>
                <button type="button" onClick={copiarNumero}>Copiar nº</button>
              </div>
            )}
          </div>
        ) : (
          <form className="driver-contato-form" onSubmit={salvarTelefone}>
            <div className="toolbar">
              <input type="tel" value={novoTel} onChange={e=>setNovoTel(e.target.value)} placeholder="(85) 99999-9999" aria-label="Novo telefone com DDD" maxLength={24} autoFocus required/>
              <button type="submit" className="primary" disabled={ocupado}>Salvar nº</button>
              {celManual && celBase && <button type="button" disabled={ocupado} onClick={async()=>{const ok=await atualizarContato(caso,'');if(ok)setEditandoTel(false)}}>Usar da base</button>}
              <button type="button" disabled={ocupado} onClick={()=>setEditandoTel(false)}>Cancelar</button>
            </div>
          </form>
        )}
        {copiaNumero && <small role="status" className="texto-suave">{copiaNumero}</small>}

        {podeEditar && definirCanal && (
          <div className="canal-confirmar" role="group" aria-label="Sinalizar canal que deu certo">
            <span className="canal-confirmar-label">Deu certo por:</span>
            {['WhatsApp','Telegram','Ligação'].map(ch=>{
              const ativo=origem.CanalPreferido===ch
              const chave=normalize(ch).replace(/[^a-z0-9]+/g,'-')
              return <button key={ch} type="button" className={'canal-btn-'+chave} aria-pressed={ativo} disabled={ocupado} onClick={()=>definirCanal(caso,ch)}>
                {ativo?'✓ ':''}{ch}
              </button>
            })}
            {origem.CanalPreferidoPorNome && <small className="texto-suave">({origem.CanalPreferidoPorNome})</small>}
          </div>
        )}
      </div>
    </section>

    {!caso.aberto && casoAtivo && <article className="bloco-verificacao">
      <h3>Este entregador já possui um caso aberto mais recente</h3>
      <p><b>{casoAtivo.id}</b> · Etapa: <b>{etapas[casoAtivo.etapa] || casoAtivo.etapa}</b> · Responsável: <b>{casoAtivo.responsavel_nome}</b> · Semana {casoAtivo.ultima_semana || casoAtivo.semana_entrada} (<Badge valor={casoAtivo.prioridade_atual || casoAtivo.prioridade}/>)</p>
      <p><small>{!casoAtivo.responsavel_id
        ? 'As atualizações semanais (queda ou melhora) ficam vinculadas a este caso aberto. Como ele está sem responsável, você pode pegá-lo para a sua carteira.'
        : casoAtivo.pode_abrir
          ? 'As atualizações semanais (queda ou melhora) ficam vinculadas ao caso aberto mais recente.'
          : 'Este caso aberto está na carteira de '+casoAtivo.responsavel_nome+'. Caso precise assumir este entregador, solicite a transferência ao supervisor.'}</small></p>
      <div className="toolbar">
        {casoAtivo.pode_abrir && <button type="button" disabled={ocupado} onClick={()=>abrirOutro(casoAtivo)}>Abrir caso aberto ({casoAtivo.id.slice(0,12)})</button>}
        {!casoAtivo.responsavel_id && !supervisor && <button type="button" className="primary" disabled={ocupado} onClick={()=>pegarCasoAtivo(casoAtivo)}>Pegar caso ({casoAtivo.id.slice(0,12)})</button>}
        {supervisor && caso.responsavel_id && casoAtivo.responsavel_id!==caso.responsavel_id && equipe?.some(c=>c.id===caso.responsavel_id) && <button type="button" className="primary" disabled={ocupado} onClick={()=>{
          const nomeDestino=equipe.find(c=>c.id===caso.responsavel_id)?.nome || 'colaboradora'
          enviarCasoAtivo(casoAtivo,caso.responsavel_id,nomeDestino)
        }}>Enviar {casoAtivo.id.slice(0,12)} para {equipe.find(c=>c.id===caso.responsavel_id)?.nome}</button>}
      </div>
    </article>}

    <div className="cockpit-grid">
      {/* Coluna Esquerda: Diagnóstico da semana + Abas de Memória */}
      <div className="cockpit-memoria">
        {ultima && (
          <section className="panel">
            <h3>Última semana no Power BI · {rotuloSemanaBase(ultima.semana)}</h3>
            <div className="cockpit-kpis">
              {[['Horas online','horas_online'],['Pedidos','pedidos'],['Ofertas','ofertas'],['Rejeição','rejeicao_pct']].map(([nome,tipo])=>(
                <div key={tipo} className="cockpit-kpi">
                  <small>{nome}</small>
                  <strong>{indicador(ind?.[tipo],tipo)}</strong>
                </div>
              ))}
            </div>
          </section>
        )}

        <section className="panel">
          <div className="toolbar visualizacao cockpit-abas" role="tablist" aria-label="Memória do entregador">
            <button type="button" aria-pressed={abaCockpit==='historico'} onClick={()=>setAbaCockpit('historico')}>
              Atendimentos ({contatos.length})
            </button>
            <button type="button" aria-pressed={abaCockpit==='evolucao'} onClick={()=>setAbaCockpit('evolucao')}>
              Evolução Power BI ({evolucao.length})
            </button>
            <button type="button" aria-pressed={abaCockpit==='ficha'} onClick={()=>setAbaCockpit('ficha')}>
              Ficha & atividade
            </button>
          </div>

          {abaCockpit==='historico' && <>
            {contatos.length ? (
              <div className="historico-fluxo">{contatos.map(c=><p key={c.id} className="historico-item">
                {c.caso_id && c.caso_id!==caso.id && <><span className="badge badge-hist-etapa">Ciclo anterior · {c.caso_id.slice(0,12)}</span> </>}
                {c.autor_nome && <><b>{c.autor_nome}</b> · </>}
                <b>{c.resultado}</b> <BadgeCanal canal={c.canal}/>
                {c.topico && <> <span className="badge">{c.topico}</span></>}
                {' · '}{new Date(c.criado_em).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}
                {c.retorno && <small className="block texto-suave">Retorno agendado: {dataBR(c.retorno)}</small>}
                {c.observacao && <><br/>{c.observacao}</>}
              </p>)}</div>
            ) : <p className="sem-registro">Nenhum contato registrado ainda neste entregador.</p>}

            {eventos.length>0 && <>
              <h3 className="espaco-acima-12">Linha do tempo do caso ({eventos.length})</h3>
              <div className="historico-fluxo">{eventos.map(ev=><p key={ev.id} className="historico-item">
                <span className="badge">{rotuloEvento[ev.tipo]||ev.tipo}</span>{' '}
                <b>{ev.autor_nome||'Sistema'}</b>
                {ev.semana_ref && <> · {ev.semana_ref}</>}
                {' · '}{new Date(ev.criado_em).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}
                <small className="block evento-meta">
                  {ev.etapa_anterior&&ev.etapa_nova&&ev.etapa_anterior!==ev.etapa_nova ? (etapas[ev.etapa_anterior]||ev.etapa_anterior)+' → '+(etapas[ev.etapa_nova]||ev.etapa_nova) : ''}
                  {ev.responsavel_anterior_nome ? (ev.etapa_anterior&&ev.etapa_nova&&ev.etapa_anterior!==ev.etapa_nova?' · ':'')+'Dono anterior: '+ev.responsavel_anterior_nome : ''}
                  {ev.para_nome ? ' → '+ev.para_nome : ''}
                  {ev.motivo ? ' · '+ev.motivo : ''}
                </small>
              </p>)}</div>
            </>}
          </>}

          {abaCockpit==='evolucao' && <>
            {totalCiclos>1 && <p className="texto-suave espaco-abaixo-12">Histórico unificado de {totalCiclos} ciclos deste entregador.</p>}
            <div className="table"><table><thead><tr><th scope="col">Semana</th><th scope="col">Prioridade</th><th scope="col">Horas</th><th scope="col">Pedidos</th><th scope="col">Ofertas</th><th scope="col">Rejeição</th><th scope="col">Sem. 0</th></tr></thead>
              <tbody>{evolucao.map(e=><tr key={e.semana}><td>{rotuloSemanaBase(e.semana)}{e.caso_id && e.caso_id!==caso.id && <small className="block">{e.caso_id.slice(0,12)}</small>}</td><td><Badge valor={e.prioridade}/></td>
                {['horas_online','pedidos','ofertas','rejeicao_pct','semanas_inativo'].map(k=><td key={k}>{indicador(e.indicadores?.[k],k)}</td>)}
              </tr>)}</tbody></table></div>
          </>}

          {abaCockpit==='ficha' && (
            <dl className="dados-driver">
              {[
                ['Entregador',nomeExibicao],
                ['UUID',caso.entregador_id],
                ['Praça',caso.praca],
                ['Subpraça',origem['Subpraça Principal']],
                ['Próximo contato',dataBR(caso.proximo_contato)],
                ['Visualização',vistoEm?'Visualizado em '+dataHoraCurta(vistoEm):caso.responsavel_id?'Ainda não visualizado':'Sem responsável'],
                ['Último contato',ultimoContatoEm?dataHoraCurta(ultimoContatoEm)+(ultimoContatoPorNome?' · '+ultimoContatoPorNome:'')+(ultimoContatoResultado?' · '+ultimoContatoResultado:''):'Nenhum contato registrado'],
                ['Última abertura do chat',ultimaAberturaEfetiva({ultimo_acesso_em:ultimoAcessoEm,ultimo_contato_em:ultimoContatoEm,visto_em:vistoEm})?dataHoraCurta(ultimaAberturaEfetiva({ultimo_acesso_em:ultimoAcessoEm,ultimo_contato_em:ultimoContatoEm,visto_em:vistoEm}))+(ultimoAcessoPorNome?' · '+ultimoAcessoPorNome:''):'Nunca aberto'],
              ].map(([rotulo,valor])=><div key={rotulo}><dt>{rotulo}</dt><dd>{valor || '—'}</dd></div>)}
            </dl>
          )}
        </section>
      </div>

      {/* Coluna Direita Sticky: Roteiro + Formulário Inteligente sempre à mão */}
      <aside className="cockpit-acao">
        {podeEditar && (!casoAtivo || caso.aberto) ? (
          <section className="panel">
            <div className="cockpit-roteiro-box">
              <div className="cockpit-roteiro-topo">
                <small>Pergunta-chave para este motivo</small>
                <button type="button" onClick={copiarMensagemSugerida}>{copiaRoteiro ? '✓ Roteiro copiado' : 'Copiar mensagem'}</button>
              </div>
              <p>{pergunta}</p>
            </div>

            <form onSubmit={e=>{
              e.preventDefault()
              const irProx=avancarRef.current
              avancarRef.current=false
              salvar(
                'registrar_contato',
                {
                  p_id:caso.id,
                  p_canal:canalForm,
                  p_resultado:resultadoForm,
                  p_observacao:obsForm,
                  p_acao:acao,
                  p_data:acao==='agendar'?(dataRetorno||null):null,
                  p_etapa:etapaForm,
                  p_topico:topicoForm||null,
                },
                caso.aberto?'Contato registrado.':'Atendimento registrado e etapa atualizada.',
                irProx
              )
            }}>
              <h3>{caso.aberto?'Registrar atendimento':'Reabrir caso e registrar atendimento'}</h3>
              {!caso.aberto && <p className="texto-suave espaco-abaixo-12">Este caso está encerrado. Ao salvar em uma etapa aberta, ele volta para a carteira ativa.</p>}

              <div className="cockpit-form-grid">
                <label>Canal
                  <select name="canal" value={canalForm} onChange={e=>setCanalForm(e.target.value)}>
                    <option>WhatsApp</option><option>Telegram</option><option>Ligação</option><option>Outro</option>
                  </select>
                </label>
                <label>Resultado
                  <select name="resultado" value={resultadoForm} onChange={e=>mudarResultado(e.target.value)}>
                    <option>Respondeu</option><option>Sem resposta</option><option>Solicitou retorno</option><option>Retornou à operação</option><option>Número inválido</option><option>Recusou</option>
                  </select>
                </label>
                <label className="span-2">Motivo / tópico relatado
                  <select name="topico" value={topicoForm} onChange={e=>setTopicoForm(e.target.value)}>
                    <option value="">Detectar automaticamente pela observação</option>
                    {topicosRelatados.map(t=><option key={t}>{t}</option>)}
                  </select>
                </label>
                <label>Etapa do caso
                  <select name="etapa" value={etapaForm} onChange={e=>mudarEtapa(e.target.value)}>
                    {(caso.aberto?Object.entries(etapas).slice(1):Object.entries(etapas)).map(([id,nome])=><option key={id} value={id}>{nome}</option>)}
                  </select>
                </label>
                <label>Próximo retorno
                  <select value={acao} onChange={e=>{
                    const v=e.target.value
                    setAcao(v)
                    if(v==='agendar' && !dataRetorno)setDataRetorno(somarDiasISO(diaHoje,1))
                  }}>
                    <option value="manter">{temRetornoVencidoOuHoje?'Dar baixa no prazo de hoje':'Manter sem novo prazo'}</option>
                    <option value="agendar">Agendar data</option>
                    <option value="concluir">Limpar prazo</option>
                  </select>
                </label>

                {acao==='agendar' && (
                  <div className="span-2">
                    <label>Data do retorno
                      <input name="data" type="date" min={diaHoje} value={dataRetorno} onChange={e=>setDataRetorno(e.target.value)} required/>
                    </label>
                    <div className="chips-data-rapida" role="group" aria-label="Atalhos de data">
                      {atalhosData.map(([rotulo,iso])=>(
                        <button key={rotulo} type="button" className={dataRetorno===iso?'ativo':''} onClick={()=>setDataRetorno(iso)}>
                          {rotulo} ({iso.slice(8,10)}/{iso.slice(5,7)})
                        </button>
                      ))}
                    </div>
                  </div>
                )}

                <label className="span-2">Observação da conversa
                  <textarea name="obs" value={obsForm} onChange={e=>setObsForm(e.target.value)} placeholder="Resumo objetivo do que o entregador relatou ou combinou…" maxLength={3000}/>
                </label>
              </div>

              {dicaConsequencia && <p className={'form-dica-acao'+(dicaTipo==='info'?' info':'')}>{dicaConsequencia}</p>}

              <div className="cockpit-submit-bar">
                <button type="submit" className="primary" disabled={ocupado}>
                  {caso.aberto?'Salvar atendimento':'Salvar e reabrir'}
                </button>
                {temProximoFila && (
                  <button type="submit" disabled={ocupado} onClick={()=>{avancarRef.current=true}} title="Salva o atendimento atual e já abre o próximo entregador da fila">
                    Salvar e próximo →
                  </button>
                )}
              </div>
            </form>
          </section>
        ) : (
          <section className="panel">
            <h3>Modo consulta</h3>
            <p className="texto-suave">
              {!podeEditar
                ? 'Você está consultando o prontuário deste entregador em modo leitura.'
                : 'Este ciclo está encerrado e já existe outro caso ativo aberto para este entregador.'}
            </p>
          </section>
        )}
      </aside>
    </div>
  </div>
}
