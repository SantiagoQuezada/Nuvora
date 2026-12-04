import {useEffect,useState} from 'react'
import {client,result} from '../../lib/supabase'
import type {Laundry} from '../../lib/models'
import {ExpenseBoard,type Expense} from './ExpenseBoard'

type StoredExpense=Omit<Expense,'date'>&{spent_on:string}
async function pages<T>(load:(offset:number)=>PromiseLike<T[]|null>){
  const rows:T[]=[]
  for(let offset=0;;offset+=500){
    const page=await load(offset)??[]
    rows.push(...page)
    if(page.length<500)return rows
  }
}
export function Expenses({laundry,darkMode}:{laundry:Laundry;darkMode:boolean}){
  const [expenses,setExpenses]=useState<Expense[]>()
  const [revenue,setRevenue]=useState(0)
  const [error,setError]=useState(false)
  const [attempt,setAttempt]=useState(0)
  useEffect(()=>{
    let active=true
    setError(false)
    Promise.all([
      pages(offset=>result(client().from('expenses').select('id,category,description,spent_on,amount,notes').eq('laundry_id',laundry.id).order('spent_on',{ascending:false}).order('id').range(offset,offset+499).returns<StoredExpense[]>())),
      pages(offset=>result(client().from('orders').select('total').eq('laundry_id',laundry.id).not('paid_at','is',null).order('id').range(offset,offset+499).returns<{total:number}[]>()))
    ]).then(([rows,paid])=>{if(active){
      setExpenses(rows.map(row=>({...row,date:row.spent_on,category:row.category.charAt(0).toUpperCase()+row.category.slice(1)})))
      setRevenue(paid.reduce((sum,row)=>sum+Math.round(row.total*100),0)/100)
    }}).catch(()=>{if(active)setError(true)})
    return ()=>{active=false}
  },[laundry.id,attempt])
  if(error)return <section className="panel"><p role="alert">No se pudo cargar el registro de gastos.</p><button className="secondary" onClick={()=>setAttempt(n=>n+1)}>Reintentar</button></section>
  if(!expenses)return <p role="status">Cargando gastos…</p>
  return <ExpenseBoard expenses={expenses} revenue={revenue} currency={laundry.currency} darkMode={darkMode}
    addExpense={async data=>{
      const saved=await result(client().from('expenses').insert({laundry_id:laundry.id,category:data.category.toLowerCase(),description:data.description,amount:data.amount,spent_on:data.date,notes:data.notes||null}).select('id').single())
      if(!saved)throw new Error('No se recibió el registro del gasto.')
      setExpenses(current=>[{...data,id:saved.id},...(current??[])])
    }}
    remove={async id=>{
      await result(client().from('expenses').delete().eq('laundry_id',laundry.id).eq('id',id).select('id').single())
      setExpenses(current=>current?.filter(item=>item.id!==id))
    }}/>
}

