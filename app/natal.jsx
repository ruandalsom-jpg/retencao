'use client'

import { useEffect, useState } from 'react'

const coresLampadas = ['#ff2e4c', '#ffd166', '#2ecc71', '#38bdf8', '#ff6b6b', '#fbbf24']
const lampadas = Array.from({ length: 24 }, (_, i) => ({
  id: i,
  cor: coresLampadas[i % coresLampadas.length],
  atraso: ((i % 4) * 0.45).toFixed(2) + 's',
}))

const flocos = Array.from({ length: 22 }, (_, i) => ({
  id: i,
  esquerda: ((i * 4.7 + (i % 3) * 1.9) % 98).toFixed(1) + '%',
  duracao: (9 + (i % 7) * 2.2).toFixed(1) + 's',
  atraso: (-((i * 1.7) % 14)).toFixed(1) + 's',
  tamanho: (10 + (i % 4) * 4) + 'px',
  simbolo: i % 3 === 0 ? '❄' : i % 3 === 1 ? '✦' : '•',
}))

function TrenoPapaiNoel() {
  return (
    <div className="natal-papai-noel" aria-hidden="true">
      <svg viewBox="0 0 260 72" width="210" height="58" fill="none" xmlns="http://www.w3.org/2000/svg">
        {/* Rastro de estrelinhas douradas */}
        <circle cx="14" cy="42" r="2.2" fill="#ffd166" opacity="0.85" />
        <circle cx="28" cy="36" r="1.6" fill="#fff3b0" opacity="0.7" />
        <circle cx="6" cy="48" r="1.4" fill="#ffd166" opacity="0.55" />

        {/* Trenó vermelho e dourado */}
        <path d="M36 56 C44 62, 92 62, 108 56 C114 54, 118 48, 114 44" stroke="#f4c430" strokeWidth="3.2" strokeLinecap="round" />
        <path d="M44 52 L44 58 M92 52 L92 58" stroke="#f4c430" strokeWidth="2.5" strokeLinecap="round" />
        <path d="M40 34 C40 28, 46 28, 52 34 L94 34 C100 34, 104 38, 104 44 L100 52 L44 52 Z" fill="#c41e3a" stroke="#f4c430" strokeWidth="2" />
        {/* Saco de presentes */}
        <circle cx="56" cy="29" r="9" fill="#8b4513" />
        <rect x="61" y="21" width="8" height="8" rx="1.5" fill="#2ecc71" />
        <path d="M65 21 V29 M61 25 H69" stroke="#ffd166" strokeWidth="1.5" />

        {/* Papai Noel */}
        <circle cx="82" cy="26" r="7.5" fill="#c41e3a" />
        <circle cx="83" cy="17" r="5.2" fill="#ffd7ba" />
        {/* Barba branca */}
        <path d="M79 18 C79 24, 88 24, 88 18 Z" fill="#ffffff" />
        {/* Gorro */}
        <path d="M77 14 C79 7, 89 7, 90 14 Z" fill="#c41e3a" />
        <rect x="76.5" y="13" width="14" height="2.6" rx="1.3" fill="#ffffff" />
        <circle cx="76" cy="10" r="2.2" fill="#ffffff" />

        {/* Rédeas douradas */}
        <path d="M90 25 Q128 32 162 28 M162 28 Q192 31 218 27" stroke="#f4c430" strokeWidth="1.3" strokeDasharray="3 2" />

        {/* Rena 1 */}
        <g transform="translate(148, 22)">
          <ellipse cx="18" cy="17" rx="11" ry="6" fill="#9c6644" />
          <circle cx="29" cy="10" r="4.5" fill="#9c6644" />
          <path d="M27 6 L24 1 M27 6 L29 1 M30 6 L33 1" stroke="#5c3a21" strokeWidth="1.5" strokeLinecap="round" />
          <path d="M10 22 L6 30 M15 22 L14 31 M22 22 L25 30 M26 21 L32 28" stroke="#7f4f24" strokeWidth="2.2" strokeLinecap="round" />
          <circle cx="33.5" cy="10.5" r="1.4" fill="#2b1b12" />
        </g>

        {/* Rena 2 (Rodolfo com nariz vermelho brilhante!) */}
        <g transform="translate(202, 19)">
          <ellipse cx="18" cy="17" rx="11" ry="6" fill="#8d5524" />
          <circle cx="29" cy="10" r="4.5" fill="#8d5524" />
          <path d="M27 6 L24 1 M27 6 L29 1 M30 6 L33 1" stroke="#5c3a21" strokeWidth="1.5" strokeLinecap="round" />
          <path d="M10 22 L6 30 M15 22 L14 31 M22 22 L25 30 M26 21 L32 28" stroke="#6f411c" strokeWidth="2.2" strokeLinecap="round" />
          <circle cx="34.5" cy="10.5" r="2.4" fill="#ff2e4c" />
          <circle cx="34.5" cy="10.5" r="4.8" fill="#ff2e4c" opacity="0.35" />
        </g>
      </svg>
    </div>
  )
}

export function DecoracaoNatal() {
  const [ativo, setAtivo] = useState(true)
  const [montado, setMontado] = useState(false)

  useEffect(() => {
    setMontado(true)
    try {
      const salvo = localStorage.getItem('retencao-natal')
      const ligado = salvo !== 'desligado'
      setAtivo(ligado)
      document.documentElement.dataset.natal = ligado ? 'ativo' : 'desligado'
    } catch {
      document.documentElement.dataset.natal = 'ativo'
    }
  }, [])

  function alternar() {
    const proximo = !ativo
    setAtivo(proximo)
    document.documentElement.dataset.natal = proximo ? 'ativo' : 'desligado'
    try {
      localStorage.setItem('retencao-natal', proximo ? 'ativo' : 'desligado')
    } catch {}
  }

  if (!montado) return null

  return (
    <>
      {ativo && (
        <>
          <div className="natal-pisca-pisca" aria-hidden="true">
            <ul className="natal-fio">
              {lampadas.map(l => (
                <li
                  key={l.id}
                  className="natal-lampada"
                  style={{ '--lamp-cor': l.cor, '--lamp-atraso': l.atraso }}
                />
              ))}
            </ul>
          </div>

          <TrenoPapaiNoel />

          <div className="natal-neve" aria-hidden="true">
            {flocos.map(f => (
              <span
                key={f.id}
                className="natal-floco"
                style={{
                  left: f.esquerda,
                  fontSize: f.tamanho,
                  animationDuration: f.duracao,
                  animationDelay: f.atraso,
                }}
              >
                {f.simbolo}
              </span>
            ))}
          </div>
        </>
      )}

      <button
        type="button"
        className={'natal-toggle' + (ativo ? ' ligado' : '')}
        onClick={alternar}
        title={ativo ? 'Desativar decoração natalina' : 'Ativar tema natalino'}
        aria-pressed={ativo}
      >
        <span aria-hidden="true">🎄</span> {ativo ? 'Natal: ON' : 'Natal: OFF'}
      </button>
    </>
  )
}
