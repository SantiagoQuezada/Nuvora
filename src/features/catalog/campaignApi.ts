import {client} from '../../lib/supabase'
import {commercialDate} from './commercialApi'

export type Campaign={id:string;revision:number;discount_id:string;code:string;name:string;description:string|null;mode:'automatic'|'coupon';starts_on:string;ends_on:string;
  weekdays:number[];starts_at:string|null;ends_at:string|null;minimum_amount:number;minimum_quantity:number;first_purchase:boolean;total_limit:number|null;
  customer_limit:number|null;priority:number;status:'active'|'inactive'|'finished';uses:number;discounted:number;discount_name:string;discount_code:string;
  discount_kind:'fixed'|'percent';discount_value:number;discount_maximum:number|null}
export type Coupon={id:string;revision:number;promotion_id:string;customer_id:string|null;code:string;starts_on:string|null;ends_on:string|null;usage_limit:number|null;
  uses:number;discounted:number;active:boolean;promotion_name:string;promotion_status:Campaign['status'];campaign_start:string;campaign_end:string;campaign_limit:number|null;campaign_uses:number}
export type Redemption={invoice_id:string;invoice_number:string;currency:string;coupon_code:string|null;amount:number;redeemed_at:string;reversed_at:string|null}
export type CampaignEntity='promotion'|'coupon'
export type CampaignRow=Campaign|Coupon
export const isCampaign=(row:CampaignRow):row is Campaign=>'mode' in row
export function campaignState(row:CampaignRow){
  const active=isCampaign(row)?row.status==='active':row.active&&row.promotion_status==='active'
  if(!active)return isCampaign(row)?row.status:row.promotion_status==='finished'?'finished':'inactive'
  const today=commercialDate.format(new Date())
  const from=row.starts_on??(!isCampaign(row)?row.campaign_start:null)
  const until=row.ends_on??(!isCampaign(row)?row.campaign_end:null)
  if(from&&from>today)return 'future'
  if(until&&until<today)return 'expired'
  return 'active'
}
export function availableCoupons(row:Coupon){
  const capacity=[row.usage_limit===null?null:row.usage_limit-row.uses,row.campaign_limit===null?null:row.campaign_limit-row.campaign_uses]
    .filter((value):value is number=>value!==null)
  return capacity.length?Math.max(0,Math.min(...capacity)):null
}
export async function campaignAction<T>(shop:string,entity:CampaignEntity,operation:string,selected:string|null=null,fields:Record<string,unknown>={}){
  const {data,error}=await client().rpc('manage_catalog_campaign',{shop,entity,operation,selected,fields})
  if(error){
    if(['42501','P0001'].includes(error.code)&&!error.message.startsWith('permission denied'))throw Error(error.message)
    if(error.code==='23514'||error.code?.startsWith('22'))throw Error('Revisa las fechas, el código y los límites indicados.')
    throw Error('No se pudo guardar o consultar el registro. Vuelve a intentar.')
  }
  return data as T
}
