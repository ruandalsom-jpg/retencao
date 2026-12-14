import { IBM_Plex_Sans, IBM_Plex_Mono } from 'next/font/google'
import './globals.css'
import { TemaProvider } from './tema'

const sans = IBM_Plex_Sans({
  subsets: ['latin'],
  weight: ['400', '500', '600'],
  variable: '--font-sans',
  display: 'swap',
})

const mono = IBM_Plex_Mono({
  subsets: ['latin'],
  weight: ['400', '500'],
  variable: '--font-mono',
  display: 'swap',
})

export const metadata = {
  title: 'Retenção de Frota',
  icons: { icon: '/logo.png', apple: '/logo.png' },
}

export default function Layout({ children }) {
  return (
    <html lang="pt-BR" className={`${sans.variable} ${mono.variable}`} suppressHydrationWarning>
      <head>
        <script
          dangerouslySetInnerHTML={{
            __html: "try{document.documentElement.dataset.tema=localStorage.getItem('retencao-tema')==='escuro'?'escuro':'claro'}catch(e){}",
          }}
        />
      </head>
      <body>
        <TemaProvider>{children}</TemaProvider>
      </body>
    </html>
  )
}
