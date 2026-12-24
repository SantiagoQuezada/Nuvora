import {client,result} from '../../lib/supabase'
import type {Customer} from '../../lib/models'

export async function searchWorkspaceCustomers(shop:string,search:string,signal:AbortSignal):Promise<Customer[]>{
  return await result(client().rpc('workspace_customer_search',{shop,search:search.slice(0,120)}).abortSignal(signal)) as Customer[]
}
