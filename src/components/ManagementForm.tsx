import {useState,type FormEvent,type ReactNode} from 'react'
import {AlertCircle,ChevronDown} from 'lucide-react'

type Errors=Record<string,string>

export function ManagementSelect({children,...props}:React.SelectHTMLAttributes<HTMLSelectElement>){
  return <span className="management-select">
    <select {...props}>{children}</select><ChevronDown size={16} aria-hidden="true"/>
  </span>
}

export function FieldError({id,message}:{id:string;message?:string}){
  return message?<small id={id} className="management-field-error">{message}</small>:null
}

export function ManagementForm({children,validate,save,success}:{children:(errors:Errors)=>ReactNode;validate:(fields:FormData)=>Errors;save:(fields:FormData)=>Promise<void>;success?:string}){
  const [errors,setErrors]=useState<Errors>({})
  const [message,setMessage]=useState('')
  const [complete,setComplete]=useState(false)
  const [busy,setBusy]=useState(false)
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(busy)return
    const form=event.currentTarget
    const fields=new FormData(form)
    const validation=validate(fields)
    setErrors(validation);setMessage('');setComplete(false)
    const first=Object.keys(validation)[0]
    if(first){
      setMessage('Revisa los campos marcados y vuelve a intentarlo.')
      const input=form.elements.namedItem(first)
      if(input instanceof HTMLElement)input.focus()
      return
    }
    setBusy(true)
    try{await save(fields);setComplete(true)}
    catch(error){setMessage(error instanceof Error?error.message:'No se pudo guardar. Vuelve a intentarlo.')}
    finally{setBusy(false)}
  }
  return <form noValidate onSubmit={submit} className="management-form">
    {message&&<p role="alert" className="management-alert"><AlertCircle size={17} aria-hidden="true"/>{message}</p>}
    {complete&&success&&<p role="status" className="management-success">{success}</p>}
    <fieldset disabled={busy} className="management-fields">{children(errors)}</fieldset>
  </form>
}
