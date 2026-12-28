'use client'

import { useEffect, useRef } from 'react'

export function DialogoConfirmacao({
  aberto,
  titulo,
  descricao,
  textoConfirmar = 'Confirmar',
  textoCancelar = 'Cancelar',
  perigo = false,
  ocupado = false,
  onConfirmar,
  onCancelar,
  children,
}) {
  const ref = useRef(null)

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (aberto && !dialog.open) dialog.showModal()
    if (!aberto && dialog.open) dialog.close()
  }, [aberto])

  return (
    <dialog
      ref={ref}
      className="confirmacao-lote"
      aria-labelledby="dialogo-confirmacao-titulo"
      onCancel={e => {
        e.preventDefault()
        if (!ocupado) onCancelar?.()
      }}
      onClick={e => {
        if (e.target === e.currentTarget && !ocupado) onCancelar?.()
      }}
    >
      <h2 id="dialogo-confirmacao-titulo">{titulo}</h2>
      {descricao && <p>{descricao}</p>}
      {children}
      <div className="toolbar">
        <button type="button" autoFocus disabled={ocupado} onClick={onCancelar}>
          {textoCancelar}
        </button>
        <button
          type="button"
          className={perigo ? 'confirmar-remocao' : 'primary'}
          disabled={!aberto || ocupado}
          onClick={onConfirmar}
        >
          {ocupado ? 'Aguarde…' : textoConfirmar}
        </button>
      </div>
    </dialog>
  )
}
