import type { Customer, Delivery, Order, Service } from '../lib/models'
import { client, result } from '../lib/supabase'

export type WorkspaceData = { customers: Customer[]; services: Service[]; orders: Order[]; deliveries: Delivery[] }

export async function loadWorkspaceData(shop: string, courier: boolean): Promise<WorkspaceData> {
    const supabase = client()
    async function loadCustomers() {
      const rows: Customer[] = []
      for (let start=0;;start+=250) {
        const batch = await result(supabase.from('customers').select('*').eq('laundry_id',shop)
          .order('id').range(start,start+249).returns<Customer[]>())
        rows.push(...(batch??[]))
        if ((batch?.length??0)<250) return rows.sort((left,right)=>left.name.localeCompare(right.name,'es'))
      }
    }
    async function loadOrders(){
      const rows:Order[]=[]
      let legacy=false
      for(let start=0;;start+=250){
        const page=(columns:string)=>supabase.from('orders').select(columns).eq('laundry_id',shop)
          .order('created_at',{ascending:false}).order('id').range(start,start+249).returns<(Order & {items_total?:number|null})[]>()
        let response=await page(legacy?'*':'*,order_items(*)')
        if(!legacy&&response.error?.code==='PGRST200'){
          legacy=true
          response=await page('*')
        }
        if(response.error)throw response.error
        if(legacy&&response.data.some(o=>o.items_total!=null))throw Error('No se pudo cargar el detalle de la orden.')
        rows.push(...response.data)
        if(response.data.length<250)return rows
      }
    }
    async function loadServices(){
      const rows:Service[]=[]
      for(let offset=0;;offset+=250){
        const page=await result(supabase.from('services').select('*,catalog_category:catalog_categories(sort_order)').eq('laundry_id',shop)
          .order('name').order('id').range(offset,offset+249).returns<Service[]>())
        rows.push(...(page??[]))
        if((page?.length??0)<250)return rows
      }
    }
    async function delivery(){
      const rows:Delivery[]=[]
      for(let offset=0;;offset+=250){
        const page=await result(supabase.from('deliveries').select('*').eq('laundry_id',shop)
          .order('scheduled_at',{ascending:false}).order('id').range(offset,offset+249).returns<Delivery[]>())
        rows.push(...(page??[]))
        if((page?.length??0)<250)return rows
      }
    }
  const [deliveries, customers, services, orders] = await Promise.all([
    delivery(),
    courier ? [] : loadCustomers(),
    courier ? [] : loadServices(),
    courier ? [] : loadOrders(),
  ])
  return { customers: customers ?? [], services: services ?? [], orders: orders ?? [], deliveries: deliveries ?? [] }
}
