import {useEffect,useId,useRef,useState} from 'react'
import {CircleHelp} from 'lucide-react'
import type {ActionTone} from './ActionFeedback'

export type Question={title:string;message:string;action:string;danger?:boolean;stateLabel?:string;tone?:ActionTone}

export function useConfirmation(){
  const [question,setQuestion]=useState<Question|null>(null)
  const answer=useRef<((ok:boolean)=>void)|null>(null)
  const dialog=useRef<HTMLDialogElement>(null)
  const messageId=useId()
  useEffect(()=>{if(question)dialog.current?.showModal()},[question])
  useEffect(()=>()=>{answer.current?.(false)},[])
  function ask(question:Question){
    answer.current?.(false)
    return new Promise<boolean>(resolve=>{answer.current=resolve;setQuestion(question)})
  }
  function finish(ok:boolean){
    dialog.current?.close()
    answer.current?.(ok)
    answer.current=null
    setQuestion(null)
  }
  const confirmation=question&&<dialog ref={dialog} role="alertdialog" aria-label={question.title} aria-describedby={messageId} className={'nuvora-confirm '+(question.stateLabel?'state-confirm':'')} onCancel={e=>{e.preventDefault();finish(false)}}>
    <h2><CircleHelp size={20}/>{question.title}</h2><p id={messageId}>{question.message}</p>
    {question.stateLabel&&<p>Nuevo estado: <b>{question.stateLabel}</b></p>}
    <div><button autoFocus className="secondary" onClick={()=>finish(false)}>{question.stateLabel?'Cancelar':'Volver'}</button>
    <button className="primary" data-action={question.danger?'delete':question.tone??(question.stateLabel?'advance':'edit')} onClick={()=>finish(true)}>{question.action}</button></div>
  </dialog>
  return {ask,confirmation}
}
