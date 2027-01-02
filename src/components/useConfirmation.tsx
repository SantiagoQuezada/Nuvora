import {useEffect,useId,useRef,useState} from 'react'
import {CircleHelp,TriangleAlert,Trash2,CircleX,Info} from 'lucide-react'
import type {ActionTone} from './ActionFeedback'

export type Question={title:string;message:string;action:string;danger?:boolean;stateLabel?:string;tone?:ActionTone;kind?:"warning"|"error"|"info"|"confirm"}

export function useConfirmation(){
  const [question,setQuestion]=useState<Question|null>(null)
  const answer=useRef<((ok:boolean)=>void)|null>(null)
  const dialog=useRef<HTMLDialogElement>(null)
  const messageId=useId()
  useEffect(()=>{if(question)dialog.current?.showModal()},[question])
  useEffect(()=>()=>{answer.current?.(false)},[])
  function ask(question:Question){
    if(answer.current)return Promise.resolve(false)
    return new Promise<boolean>(resolve=>{answer.current=resolve;setQuestion(question)})
  }
  function finish(ok:boolean){
    if(!answer.current)return
    dialog.current?.close()
    answer.current?.(ok)
    answer.current=null
    setQuestion(null)
  }
  const destructive=question?.danger||question?.tone==='delete'
  const kind=destructive?'danger':question?.kind??(question?.stateLabel?'warning':'confirm')
  const Icon={danger:Trash2,error:CircleX,warning:TriangleAlert,info:Info,confirm:CircleHelp}[kind]
  const confirmation=question&&<dialog data-kind={kind} ref={dialog} role="alertdialog" aria-label={question.title} aria-describedby={messageId} className={'nuvora-confirm '+(question.stateLabel?'state-confirm':'')} onCancel={e=>{e.preventDefault();finish(false)}}>
    <h2><Icon aria-hidden="true" size={20}/>{question.title}</h2><p id={messageId}>{question.message}</p>
    {question.stateLabel&&<p>Nuevo estado: <b>{question.stateLabel}</b></p>}
    <div><button type="button" autoFocus className="secondary" onClick={()=>finish(false)}>{question.stateLabel?'Cancelar':'Volver'}</button>
    <button type="button" className="primary" data-action={question.danger?'delete':question.tone??(question.stateLabel?'advance':'edit')} onClick={()=>finish(true)}>{question.action}</button></div>
  </dialog>
  return {ask,confirmation}
}
