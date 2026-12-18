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
  const shAtual=numeroIndicador(atual?.indicadores?.horas_online)
  const pedAtual=numeroIndicador(atual?.indicadores?.pedidos)
  const zerado=(shAtual===null || shAtual<=0) && (pedAtual===null || pedAtual<=0)
  if (pAtual===4) {
    if (zerado) return null
    if (pAnterior!==null && pAnterior<4) return 'melhora'
    const shAnt=numeroIndicador(anterior?.indicadores?.horas_online)
    if (shAtual!==null && shAnt!==null && shAtual>shAnt) return 'melhora'
    return null
  }
  if (pAtual!==null && pAnterior!==null && pAtual!==pAnterior) {
    if (pAtual>pAnterior) return zerado ? null : 'melhora'
    return 'piora'
  }
  for (const chave of ['horas_online','pedidos']) {
    const vAtual=numeroIndicador(atual?.indicadores?.[chave]), vAnterior=numeroIndicador(anterior?.indicadores?.[chave])
    if (vAtual!==null && vAnterior!==null && vAtual!==vAnterior) {
      if (vAtual>vAnterior) return zerado ? null : 'melhora'
      return 'piora'
    }
  }
  return null
}
