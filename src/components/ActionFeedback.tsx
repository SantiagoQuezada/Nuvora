import {CheckCircle2} from 'lucide-react'
import {createContext,useCallback,useContext,useEffect,useRef,useState,type ReactNode} from 'react'
import './action-feedback.css'

export type ActionTone='delete'|'edit'|'create'|'view'|'advance'|'payment'
type Notice={message:string;dark:boolean;after?:()=>void}
const FeedbackContext=createContext<(message:string,after?:()=>void)=>void>(()=>{})

export function ActionFeedback({children}:{children:ReactNode}){
  const [notices,setNotices]=useState<Notice[]>([])
  const dialog=useRef<HTMLDialogElement>(null)
  const notice=notices[0]
  const success=useCallback((message:string,after?:()=>void)=>{
    setNotices(items=>[...items,{message,dark:!!document.querySelector('[data-theme="dark"]'),after}])
  },[])
  useEffect(()=>{
    const node=dialog.current
    if(notice&&node&&!node.open)node.showModal()
  },[notice])
  function dismiss(){
    dialog.current?.close()
    setNotices(items=>items.slice(1))
    notice?.after?.()
  }
  return <FeedbackContext.Provider value={success}>
    {children}
    {notice&&<dialog ref={dialog} data-theme={notice.dark?'dark':'light'} className="nuvora-confirm action-success"
      role="alertdialog" aria-labelledby="action-success-message" onCancel={event=>{event.preventDefault();dismiss()}}>
      <CheckCircle2 size={24} aria-hidden="true" className="action-success-icon"/>
      <h2 id="action-success-message">{notice.message}</h2>
      <button type="button" autoFocus className="primary" data-action="create" onClick={dismiss}>Aceptar</button>
    </dialog>}
  </FeedbackContext.Provider>
}

export function useActionSuccess(){return useContext(FeedbackContext)}
import './dialog-system.css'
