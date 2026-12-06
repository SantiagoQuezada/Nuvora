import type {BillingOverview} from '../billing/billingApi'
import {useEffect,useState} from 'react'
import {client,result} from '../../lib/supabase'
import type {Laundry} from '../../lib/models'
import {ExpenseBoard,type Expense} from './ExpenseBoard'

type StoredExpense=Omit<Expense,'date'>&{spent_on:string;branch_id?:string}
async function pages<T>(load:(offset:number)=>PromiseLike<T[]|null>){
  const rows:T[]=[]
  for(let offset=0;;offset+=500){
    const page=await load(offset)??[]
    rows.push(...page)
    if(page.length<500)return rows
  }
}
export function Expenses({laundry,darkMode,branchId,canCreate,branches,billing}:{billing:BillingOverview;laundry:Laundry;darkMode:boolean;branchId?:string;canCreate?:boolean;branches?:{id:string;name:string}[]}){
  const [expenses,setExpenses]=useState<Expense[]>()
  const [revenue,setRevenue]=useState(0)
  const [error,setError]=useState(false)
  const [attempt,setAttempt]=useState(0)
  useEffect(()=>{
    let active=true
    setError(false)
    const expensesQuery=()=>client().from('expenses').select((branches?.length?'branch_id,':'')+'id,category,description,spent_on,amount,notes').eq('laundry_id',laundry.id)
    const revenueQuery=()=>client().from('orders').select('total').eq('laundry_id',laundry.id).not('paid_at','is',null)
    Promise.all([
      pages(offset=>result((branchId?expensesQuery().eq('branch_id',branchId):expensesQuery()).order('spent_on',{ascending:false}).order('id').range(offset,offset+499).returns<StoredExpense[]>())),
      billing.enabled?Promise.resolve((billing.rows??[]).filter(row=>row.currency===laundry.currency).map(row=>({total:row.received-row.voided-row.refunded}))):pages(offset=>result((branchId?revenueQuery().eq('branch_id',branchId):revenueQuery()).order('id').range(offset,offset+499).returns<{total:number}[]>()))
    ]).then(([rows,paid])=>{if(active){
      setExpenses(rows.map(row=>({...row,branchName:branches?.find(branch=>branch.id===row.branch_id)?.name,date:row.spent_on,category:row.category.charAt(0).toUpperCase()+row.category.slice(1)})))
      setRevenue(paid.reduce((sum,row)=>sum+Math.round(row.total*100),0)/100)
    }}).catch(()=>{if(active)setError(true)})
    return ()=>{active=false}
  },[laundry.id,attempt,branchId,branches,billing,laundry.currency])
  if(error)return <section className="panel"><p role="alert">No se pudo cargar el registro de gastos.</p><button className="secondary" onClick={()=>setAttempt(n=>n+1)}>Reintentar</button></section>
  if(!expenses)return <p role="status">Cargando gastos…</p>
  return <ExpenseBoard canCreate={canCreate} expenses={expenses} revenue={revenue} currency={laundry.currency} darkMode={darkMode}
    addExpense={async data=>{
      const saved=await result(client().from('expenses').insert({laundry_id:laundry.id,...(branchId?{branch_id:branchId}:{}),category:data.category.toLowerCase(),description:data.description,amount:data.amount,spent_on:data.date,notes:data.notes||null}).select('id').single())
      if(!saved)throw new Error('No se recibió el registro del gasto.')
      setExpenses(current=>[{...data,id:saved.id,branchName:branches?.find(branch=>branch.id===branchId)?.name},...(current??[])])
    }}
    remove={async id=>{
      await result(client().from('expenses').delete().eq('laundry_id',laundry.id).eq('id',id).select('id').single())
      setExpenses(current=>current?.filter(item=>item.id!==id))
    }}/>
}
