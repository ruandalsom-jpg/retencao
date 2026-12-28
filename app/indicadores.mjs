// Sheets exports localized display strings; new imports may also contain numbers.
export function numeroIndicador(valor) {
  if (typeof valor==='number') return Number.isFinite(valor)?valor:null
  let texto=String(valor??'').trim().replace(/\s|%/g,'')
  if (!texto) return null
  if (texto.includes(',')) texto=texto.replace(/\./g,'').replace(',','.')
  if (!/^[+-]?\d+(\.\d+)?$/.test(texto)) return null
  const numero=Number(texto)
  return Number.isFinite(numero)?numero:null
}

export function indicador(valor,tipo) {
  const numero=numeroIndicador(valor)
  if (numero===null) return '—'
  const inteiro=['pedidos','ofertas','semanas_inativo'].includes(tipo)
  const texto=numero.toLocaleString('pt-BR',{maximumFractionDigits:inteiro?0:2})
  // rejeicao_pct is already in percentage points. Never infer a ratio from magnitude.
  return texto+(tipo==='horas_online'?' h':tipo==='rejeicao_pct'?'%':'')
}

export function semanaIsoAtual() {
  const hojeSp = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Sao_Paulo' }).format(new Date())
  const d = new Date(hojeSp + 'T12:00:00Z')
  d.setUTCDate(d.getUTCDate() - ((d.getUTCDay() + 6) % 7) + 3)
  const ano = d.getUTCFullYear()
  const semana = Math.ceil(((d - Date.UTC(ano, 0, 1, 12)) / 86400000 + 1) / 7)
  return ano + '-W' + String(semana).padStart(2, '0')
}

export const eSemanaParcial = semana => Boolean(semana && String(semana).trim() === semanaIsoAtual())
export const rotuloSemanaBase = semana => semana ? (eSemanaParcial(semana) ? semana + ' (Parcial)' : semana) : ''

const nivelPrioridade={monitoramento:4,media:3,'média':3,alta:2,reativacao:1,'reativação':1}
const pesoPrioridade=valor=>nivelPrioridade[String(valor??'').trim().toLowerCase()]??null

export function tendenciaSemanal(evolucao) {
  if (!Array.isArray(evolucao) || evolucao.length<2) return null
  const [atual,anterior]=[...evolucao].sort((a,b)=>String(b.semana||'').localeCompare(String(a.semana||'')))
  const pAtual=pesoPrioridade(atual?.prioridade), pAnterior=pesoPrioridade(anterior?.prioridade)
  const shAtRaw=numeroIndicador(atual?.indicadores?.horas_online)
  const pedAtRaw=numeroIndicador(atual?.indicadores?.pedidos)
  const shAntRaw=numeroIndicador(anterior?.indicadores?.horas_online)
  const pedAntRaw=numeroIndicador(anterior?.indicadores?.pedidos)
  if ((shAtRaw===null && pedAtRaw===null) || (shAntRaw===null && pedAntRaw===null)) return null
  const shAt=shAtRaw??0, pedAt=pedAtRaw??0, shAnt=shAntRaw??0, pedAnt=pedAntRaw??0
  const prodAt=shAt>=1.0 || pedAt>=1
  const prodAnt=shAnt>=1.0 || pedAnt>=1
  if (prodAnt && !prodAt) return 'piora'
  if (pAtual!==null && pAnterior!==null && pAtual!==pAnterior) {
    if (pAtual>pAnterior) return prodAt ? 'melhora' : null
    return 'piora'
  }
  if (prodAt && (pedAt>=pedAnt+1 || (shAt>=shAnt+1.0 && pedAt>=pedAnt))) return 'melhora'
  if (pedAt<=pedAnt-1 || (shAt<=shAnt-1.0 && pedAt<=pedAnt)) return 'piora'
  return null
}
