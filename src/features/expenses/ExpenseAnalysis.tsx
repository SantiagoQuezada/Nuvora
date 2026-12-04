import {money} from '../../lib/supabase'
import type {Expense} from './ExpenseBoard'
import './expenses.css'

export type Period={mode:'all'|'day'|'month'|'year'|'range';day:string;month:string;year:string;from:string;to:string}
export function inPeriod(date:string,p:Period){
  switch(p.mode){
    case 'all':return true
    case 'day':return date===p.day
    case 'month':return date.slice(0,7)===p.month
    case 'year':return date.slice(0,4)===p.year
    case 'range':return !!p.from&&!!p.to&&date>=p.from&&date<=p.to
  }
}
export function ExpenseFilters({period:p,change}:{period:Period;change:(value:Period)=>void}){
  function field(key:'day'|'month'|'year'|'from'|'to',label:string,type:string){
    return <label>{label}<input type={type} value={p[key]} min={key==='year'?'1':key==='to'?p.from:undefined} max={key==='year'?'9999':undefined}
      onChange={e=>change({...p,[key]:e.target.value})}/></label>
  }
  return <div className="expense-filters"><label>Período<select value={p.mode} onChange={e=>change({...p,mode:e.target.value as Period['mode']})}>
    <option value="all">Todo el historial</option><option value="day">Día</option><option value="month">Mes</option><option value="year">Año</option><option value="range">De fecha a fecha</option></select></label>
    {p.mode==='day'&&field('day','Día','date')}{p.mode==='month'&&field('month','Mes','month')}{p.mode==='year'&&field('year','Año','number')}
    {p.mode==='range'&&<>{field('from','Desde','date')}{field('to','Hasta','date')}{(!p.from||!p.to||p.from>p.to)&&<p role="alert">Elige un intervalo válido. La fecha final debe ser igual o posterior a la inicial.</p>}</>}
  </div>
}

function Bars({title,entries,currency}:{title:string;entries:[string,number][];currency:string}){
  const peak=entries.reduce((max,[,cents])=>Math.max(max,cents),1)
  return <section className="expense-chart"><h3>{title}</h3>
    {entries.length?<ul>{entries.map(([label,cents])=><li key={label}><div><span>{label}</span><strong>{money(cents/100,currency)}</strong></div>
      <div className="expense-track"><i style={{width:100*cents/peak+'%'}}/></div></li>)}</ul>:<p>Sin gastos para los filtros seleccionados.</p>}</section>
}
export function ExpenseCharts({rows,currency,period}:{rows:Expense[];currency:string;period:Period}){
  const byTime=new Map<string,number>(),byCategory=new Map<string,number>()
  const monthly=period.mode==='all'||period.mode==='year'||(period.mode==='range'&&period.from.slice(0,7)!==period.to.slice(0,7))
  for(const expense of rows){
    const time=monthly?expense.date.slice(0,7):expense.date,cents=Math.round(expense.amount*100)
    byTime.set(time,(byTime.get(time)??0)+cents)
    byCategory.set(expense.category,(byCategory.get(expense.category)??0)+cents)
  }
  return <div className="expense-analysis"><Bars title={monthly?'Evolución mensual del gasto':'Evolución diaria del gasto'} entries={[...byTime].sort(([a],[b])=>a.localeCompare(b))} currency={currency}/>
    <Bars title="Gastos por categoría · Selección" entries={[...byCategory].sort((a,b)=>b[1]-a[1])} currency={currency}/></div>
}

