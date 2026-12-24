import type { FinancialSummary } from '../../lib/models'

export type Contact={name:string;phone:string;email:string;address:string;document_no:string;document_type?: "cedula" | "passport";district:string}
export type Customer=Contact & {id:string;createdAt:string;totalOrders:number;totalSpent:number;totalSpentByCurrency?:{currency:string;net:number}[];archived?:boolean;lastOrder:string|null}
export type DirectoryStats={customers:number;active:number;orders:number;spent:number}
export const directoryPageKey=(search:string,page:number,selected='')=>JSON.stringify([search,page,selected])
export type RemoteDirectory={key:string;total:number;stats?:DirectoryStats;loading:boolean;error:string;request:(search:string,page:number)=>void;retry:()=>void}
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
