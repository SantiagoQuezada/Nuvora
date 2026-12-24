import { lazy, StrictMode, Suspense } from 'react'
import { createRoot } from 'react-dom/client'
import {MotionConfig} from 'motion/react'
import {ActionFeedback} from './components/ActionFeedback'
import { App } from './app/App'
import './styles.css'

const PreviewWorkspace=lazy(()=>import('./app/PreviewWorkspace').then(module=>({default:module.PreviewWorkspace})))

createRoot(document.getElementById('root')!).render(
  <StrictMode><MotionConfig reducedMotion="user"><ActionFeedback><Suspense fallback={<main className="gate" role="status">Abriendo Nuvora…</main>}>{location.pathname.startsWith('/vista-') ? <PreviewWorkspace /> : <App />}</Suspense></ActionFeedback></MotionConfig></StrictMode>,
)
