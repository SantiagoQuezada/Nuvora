import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { PreviewWorkspace } from './app/PreviewWorkspace'
import { App } from './app/App'
import './styles.css'

createRoot(document.getElementById('root')!).render(
  <StrictMode>{location.pathname.startsWith('/vista-') ? <PreviewWorkspace /> : <App />}</StrictMode>,
)
