import {client} from '../../lib/supabase'
import type {DiscountUsage} from './discountApi'

export type CommercialState='active'|'future'|'off_hours'|'exhausted'|'inactive'|'expired'|'finished'|'discount_inactive'|'manual_only'

export type Campaign={id:string;revision:number;discount_id:string;code:string;name:string;description:string|null;mode:'automatic'|'coupon';starts_on:string;ends_on:string;
  weekdays:number[];starts_at:string|null;ends_at:string|null;minimum_amount:number;minimum_quantity:number;first_purchase:boolean;total_limit:number|null;
  customer_limit:number|null;priority:number;status:'active'|'inactive'|'finished';uses:number;discounted:number;discount_name:string;discount_code:string;
  discount_kind:'fixed'|'percent';discount_value:number;discount_maximum:number|null;target_unit_id:string|null;
  commercial_state:CommercialState;discount_usage_mode:DiscountUsage}
export type Coupon={id:string;revision:number;promotion_id:string;customer_id:string|null;code:string;starts_on:string|null;ends_on:string|null;usage_limit:number|null;
  uses:number;discounted:number;active:boolean;promotion_name:string;promotion_status:Campaign['status'];campaign_start:string;campaign_end:string;campaign_limit:number|null;campaign_uses:number;
  commercial_state:CommercialState}
export type Redemption={invoice_id:string;invoice_number:string;currency:string;coupon_code:string|null;amount:number;redeemed_at:string;reversed_at:string|null}
export type CampaignEntity='promotion'|'coupon'
export type CampaignRow=Campaign|Coupon
export const isCampaign=(row:CampaignRow):row is Campaign=>'mode' in row
export const campaignState=(row:CampaignRow)=>row.commercial_state
export function availableCoupons(row:Coupon){
  if(campaignState(row)!=='active')return 0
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
