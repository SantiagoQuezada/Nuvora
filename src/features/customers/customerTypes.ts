import type { FinancialSummary } from '../../lib/models'

export type Contact={contact_phone?:string;location_hint?:string;service_notes?:string;name:string;phone:string;email:string;address:string;document_no:string;document_type?: "cedula" | "passport";district:string}
export type Customer=Contact & {id:string;record_revision?:number;createdAt:string;totalOrders:number;totalSpent:number;totalSpentByCurrency?:{currency:string;net:number}[];archived?:boolean;lastOrder:string|null}
export type DirectoryStats={customers:number;active:number;orders:number;spent?:number;archived?:number}
export const directoryPageKey=(search:string,page:number,selected='',state='active',sort='name')=>JSON.stringify([search,page,selected,state,sort])
export type RemoteDirectory={key:string;total:number;stats?:DirectoryStats;loading:boolean;error:string;request:(search:string,page:number,state?:string,sort?:string)=>void;profile?:(id:string,signal:AbortSignal)=>Promise<CustomerProfile>;retry:()=>void}
export type HistoryFilters={from:string;to:string;order:string}
export type DeliveryMovement = {
  id: string; direction: 'pickup' | 'dropoff'; status: string; scheduledAt: string
  completedAt: string | null; completedBy: string | null; address: string
}
export type Visit = {
  financial?:FinancialSummary;ledgerRequired?:boolean;orderNumber?:string
  branchName?:string
  id: string; date: string; service: string; quantity: number; status: string; total: number
  items?: {name:string;article:string|null;quantity:number;unit:string;unitPrice:number}[]; notes?:string|null; priority?:string; unitPrice: number; paymentMethod: string | null; paidAt: string | null
  dueAt: string | null; movements: DeliveryMovement[]
}
export type CommercialBalance={currency:string;billed:number;collected:number;pending:number;free:number;reserved:number}
export type CustomerProfile=Customer & {finance:CommercialBalance[]|null}
