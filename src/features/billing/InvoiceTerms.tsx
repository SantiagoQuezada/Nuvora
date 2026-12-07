export type InvoiceTerms={condition:'cash'|'credit';due:string|null}

export function invoiceBusinessDay(offset=0){
  const parts=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santo_Domingo',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts()
  const part=(type:string)=>Number(parts.find(item=>item.type===type)?.value)
  return new Date(Date.UTC(part('year'),part('month')-1,part('day')+offset)).toISOString().slice(0,10)
}

export function InvoiceTermsFields({terms,change,canOfferCredit}:{terms:InvoiceTerms;change:(terms:InvoiceTerms)=>void;canOfferCredit:boolean}){
  const today=invoiceBusinessDay()
  return <>
    <label>Condición de pago<select value={terms.condition} onChange={e=>change(e.target.value==='credit'
      ?{condition:'credit',due:invoiceBusinessDay(30)}:{condition:'cash',due:null})}>
      <option value="cash">Contado</option>
      {(canOfferCredit||terms.condition==='credit')&&<option value="credit">Crédito</option>}
    </select></label>
    {terms.condition==='credit'&&<>
      <label>Fecha de vencimiento<input type="date" required min={today} value={terms.due??''} onChange={e=>change({...terms,due:e.target.value})}/></label>
      <div className="bill-actions" aria-label="Elegir plazo">{[7,15,30,60].map(days=>
        <button type="button" key={days} className="secondary" aria-pressed={terms.due===invoiceBusinessDay(days)}
          onClick={()=>change({...terms,due:invoiceBusinessDay(days)})}>{days} días</button>
      )}</div>
    </>}
  </>
}
