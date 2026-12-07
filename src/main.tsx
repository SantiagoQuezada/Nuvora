import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import {ActionFeedback} from './components/ActionFeedback'
import { PreviewWorkspace } from './app/PreviewWorkspace'
import { App } from './app/App'
import './styles.css'

createRoot(document.getElementById('root')!).render(
  <StrictMode><ActionFeedback>{location.pathname.startsWith('/vista-') ? <PreviewWorkspace /> : <App />}</ActionFeedback></StrictMode>,
)
