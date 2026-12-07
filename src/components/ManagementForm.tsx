import {useRef,useState,type FormEvent,type ReactNode} from 'react'
import {AlertCircle,ChevronDown} from 'lucide-react'
import {useActionSuccess} from './ActionFeedback'
import {useConfirmation,type Question} from './useConfirmation'

type Errors=Record<string,string>

export function ManagementSelect({children,...props}:React.SelectHTMLAttributes<HTMLSelectElement>){
  return <span className="management-select">
    <select {...props}>{children}</select><ChevronDown size={16} aria-hidden="true"/>
  </span>
}

export function FieldError({id,message}:{id:string;message?:string}){
  return message?<small id={id} className="management-field-error">{message}</small>:null
}

export function ManagementForm({children,validate,save,success,confirm}:{children:(errors:Errors)=>ReactNode;validate:(fields:FormData)=>Errors;save:(fields:FormData)=>Promise<void>;success?:string;confirm?:Question}){
  const pending=useRef(false)
  const notify=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const [errors,setErrors]=useState<Errors>({})
  const [message,setMessage]=useState('')
  const [busy,setBusy]=useState(false)
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(pending.current)return
    const form=event.currentTarget
    const fields=new FormData(form)
    const validation=validate(fields)
    setErrors(validation);setMessage('')
    const first=Object.keys(validation)[0]
    if(first){
      setMessage('Revisa los campos marcados y vuelve a intentarlo.')
      const input=form.elements.namedItem(first)
      if(input instanceof HTMLElement)input.focus()
      return
    }
    pending.current=true
    setBusy(true)
    try{if(confirm&&!await ask(confirm))return;await save(fields);if(success)notify(success)}
    catch(error){setMessage(error instanceof Error?error.message:'No se pudo guardar. Vuelve a intentarlo.')}
    finally{pending.current=false;setBusy(false)}
  }
  return <><form noValidate onSubmit={submit} className="management-form">
    {message&&<p role="alert" className="management-alert"><AlertCircle size={17} aria-hidden="true"/>{message}</p>}
    <fieldset disabled={busy} className="management-fields">{children(errors)}</fieldset>
  </form>{confirmation}</>
}
