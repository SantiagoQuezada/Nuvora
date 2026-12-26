import {Skeleton} from '../../components/Loading'
import {useEffect,useState,type FormEvent} from 'react'
import {CalendarClock,Plus,Tag} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {money} from '../../lib/formatting'
import {ExpenseDialog} from './ExpenseDialogs'
import {categoryNumber,expenseCommand,expenseDay,expenseRead,type Category,type Recurrence} from './expenseApi'

const frequencies={weekly:'Semanal',monthly:'Mensual',quarterly:'Trimestral',yearly:'Anual'} as const
const recurrenceStates={active:'Activa',paused:'Pausada',ended:'Finalizada'} as const
type Confirm=(command:()=>Promise<unknown>,title:string,message:string)=>Promise<void>

export function ExpenseCategories({shop,categories,owner,changed,confirm}:{shop:string;categories:Category[];owner:boolean;changed:()=>void;confirm:Confirm}){
  const [edit,setEdit]=useState<Category|null>(),[busy,setBusy]=useState(false),[error,setError]=useState('')
  async function save(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    const f=new FormData(event.currentTarget)
    setBusy(true);setError('')
    try{await expenseCommand(shop,undefined,'category_save',{id:edit?.id,revision:edit?.revision,name:f.get('name'),description:f.get('description')});setEdit(undefined);changed()}
    catch(e){setError((e as Error).message)}finally{setBusy(false)}
  }
  return <section className="panel management-page expense-panel">
    <header className="expense-section-title"><Tag size={20}/><h3>Categorías de gastos</h3>
      {owner&&<button className="primary" data-action="create" onClick={()=>{setError('');setEdit(null)}}><Plus size={16}/> Nueva categoría</button>}
    </header>
    <div className="expense-cards">
      {categories.map(category=><article key={category.id} className="expense-item"><div>
        <small>{categoryNumber(category.number)}</small><h4>{category.name}</h4>{category.description&&<p>{category.description}</p>}
        <span className="expense-status" data-state={category.active?'approved':'voided'}>{category.active?'Activa':'Inactiva'}</span>
      </div>{owner&&<div className="expense-actions">
        <button data-action="edit" className="secondary" onClick={()=>{setError('');setEdit(category)}}>Editar</button>
        <button data-action={category.active?'delete':'advance'} className="secondary" onClick={()=>void confirm(
          ()=>expenseCommand(shop,undefined,'category_toggle',{id:category.id,revision:category.revision}),
          category.active?'Desactivar categoría':'Activar categoría','Los gastos existentes conservarán su categoría.')}>{category.active?'Desactivar':'Activar'}</button>
      </div>}</article>)}
    </div>
    {edit!==undefined&&<ExpenseDialog title={edit?'Editar categoría':'Nueva categoría'} close={()=>setEdit(undefined)} busy={busy}>
      <form className="expense-form" onSubmit={save}>
        <label>Nombre<input name="name" required minLength={2} maxLength={80} defaultValue={edit?.name} autoFocus/></label>
        <label>Descripción<textarea name="description" maxLength={240} defaultValue={edit?.description??''}/></label>
        {error&&<p className="management-alert" role="alert">{error}</p>}
        <footer><button type="button" className="secondary" disabled={busy} onClick={()=>setEdit(undefined)}>Cancelar</button>
          <button className="primary" disabled={busy} data-action={edit?'edit':'create'}>Guardar categoría</button></footer>
      </form>
    </ExpenseDialog>}
  </section>
}

export function ExpenseRecurrences({shop,branch,categories,currency,version,changed,confirm}:{shop:string;branch?:string;
  categories:Category[];currency:string;version:number;changed:()=>void;confirm:Confirm}){
  const [edit,setEdit]=useState<Recurrence|null>(),[rows,setRows]=useState<Recurrence[]>(),[page,setPage]=useState(0)
  const [busy,setBusy]=useState(false),[error,setError]=useState(''),[fetchError,setFetchError]=useState('')
  useEffect(()=>{
    let active=true
    void expenseRead<Recurrence[]>(shop,branch,'recurrences',{offset:page*25}).then(value=>{if(active){setRows(value);setFetchError('')}})
      .catch(e=>{if(active)setFetchError(e.message)})
    return ()=>{active=false}
  },[shop,branch,version,page])
  async function save(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(!edit&&!branch)return
    const f=new FormData(event.currentTarget)
    const value=String(f.get('amount')??'').trim().replace(',','.')
    if(!/^\d{1,10}(\.\d{1,2})?$/.test(value)||Number(value)<=0){setError('Indica un importe positivo de hasta dos decimales.');return}
    setBusy(true);setError('')
    try{
      await expenseCommand(shop,edit?.branch_id??branch,'recurrence_save',{id:edit?.id,revision:edit?.revision,
        category_id:f.get('category'),concept:f.get('concept'),amount:value,frequency:f.get('frequency'),next_on:f.get('next_on')})
      setEdit(undefined);changed()
    }catch(e){setError((e as Error).message)}finally{setBusy(false)}
  }
  return <section className="panel management-page expense-panel">
    <header className="expense-section-title"><CalendarClock size={20}/><h3>Gastos recurrentes</h3>
      <button className="primary" data-action="create" disabled={!branch} onClick={()=>{setError('');setEdit(null)}}><Plus size={16}/> Nueva recurrencia</button>
    </header>
    {fetchError&&<p className="management-alert" role="alert">{fetchError}</p>}
    {!fetchError&&!rows&&<Skeleton kind="list">Consultando recurrencias…</Skeleton>}
    {rows?.length===0&&<p className="muted">Aún no hay recurrencias.</p>}
    <div className="expense-cards">{rows?.slice(0,25).map(row=><article className="expense-item" key={row.id}>
      <div><span className="expense-status" data-state={row.state==='active'?'approved':row.state==='paused'?'pending':'voided'}>{recurrenceStates[row.state]}</span>
        <h4>{row.concept}</h4><p>{row.category} · {row.branch}</p><small>{frequencies[row.frequency]} · Próxima {row.next_on}</small>
      </div><strong>{money(row.amount,row.currency)}</strong>
      {row.state!=='ended'&&<div className="expense-actions">
        <button data-action="edit" className="secondary" onClick={()=>{setError('');setEdit(row)}}>Editar</button>
        {row.state==='active'&&<button className="primary" disabled={row.next_on>row.business_day} onClick={()=>void confirm(
          ()=>expenseCommand(shop,row.branch_id,'recurrence_generate',{id:row.id,revision:row.revision,occurrence_on:row.next_on}),
          'Generar gasto','Se creará un gasto pendiente de aprobación para '+row.next_on+'.')}>Generar gasto</button>}
        <button className="secondary" onClick={()=>void confirm(()=>expenseCommand(shop,row.branch_id,row.state==='paused'?'recurrence_resume':'recurrence_pause',
          {id:row.id,revision:row.revision}),row.state==='paused'?'Reactivar recurrencia':'Pausar recurrencia','Se conservarán las ocurrencias registradas.')}>
          {row.state==='paused'?'Reactivar':'Pausar'}</button>
        <button data-action="delete" className="secondary" onClick={()=>void confirm(
          ()=>expenseCommand(shop,row.branch_id,'recurrence_end',{id:row.id,revision:row.revision}),
          'Finalizar recurrencia','Este cambio impedirá generar nuevas ocurrencias.')}>Finalizar</button>
      </div>}
    </article>)}</div>
    {!!rows&&(page>0||rows.length>25)&&<footer className="expense-pages">
      <button className="secondary" disabled={!page} onClick={()=>setPage(page-1)}>Anterior</button><span>Página {page+1}</span>
      <button className="secondary" disabled={rows.length<=25} onClick={()=>setPage(page+1)}>Siguiente</button>
    </footer>}
    {edit!==undefined&&<ExpenseDialog title={edit?'Editar recurrencia':'Nueva recurrencia'} close={()=>setEdit(undefined)} busy={busy}>
      <form className="expense-form" onSubmit={save}>
        <div className="expense-fields">
          <label>Concepto<input name="concept" minLength={3} maxLength={180} required defaultValue={edit?.concept} autoFocus/></label>
          <label>Categoría<ManagementSelect name="category" required defaultValue={edit?.category_id??''}>
            <option value="">Selecciona una categoría</option>{categories.filter(c=>c.active).map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
          </ManagementSelect></label>
          <label>Importe estimado · {edit?.currency??currency}<input name="amount" inputMode="decimal" maxLength={13} required defaultValue={edit?.amount.toFixed(2)}/></label>
          {edit?<p className="expense-note">{frequencies[edit.frequency]} · Próxima ocurrencia el {edit.next_on}</p>:<>
            <label>Frecuencia<ManagementSelect name="frequency" defaultValue="monthly">{Object.entries(frequencies).map(([id,name])=><option value={id} key={id}>{name}</option>)}</ManagementSelect></label>
            <label>Primera fecha<input type="date" name="next_on" required min={expenseDay()} defaultValue={expenseDay()}/></label>
          </>}
        </div>
        {error&&<p className="management-alert" role="alert">{error}</p>}
        <footer><button type="button" className="secondary" disabled={busy} onClick={()=>setEdit(undefined)}>Cancelar</button>
          <button className="primary" disabled={busy} data-action={edit?'edit':'create'}>Guardar recurrencia</button></footer>
      </form>
    </ExpenseDialog>}
  </section>
}
