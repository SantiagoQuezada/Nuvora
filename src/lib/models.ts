export type Role = 'owner' | 'manager' | 'cashier' | 'operator' | 'courier'
export type Laundry = { id: string; name: string; currency: string }
export type Membership = { staff_name?:string|null; role: Role; laundries: Laundry | null }
export type Customer = { archived?:boolean; document_no?:string|null; document_type?: "cedula"|"passport"; id: string; name: string; phone: string | null; email?: string | null; address?: string | null; created_at?: string | null }
export type Service = { category?:string; catalog_category?:{sort_order:number}; quantity_precision?:number; initial_unit?:string; id: string; name: string; unit: string; price: number; active: boolean }
export type OrderStatus = 'received' | 'washing' | 'ready' | 'completed' | 'cancelled'
export type Order = { reference?:string;steps?:OrderStep[]; order_number?:string; branch_id?:string;branchName?:string; revision?:number; payment_method?:string|null;service_name?:string|null;unit_price?:number; priority?:string; notes?:string|null; order_items?:OrderItem[]; id: string; customer_id: string; service_id: string; quantity: number; total: number; status: OrderStatus; created_at: string; due_at: string | null; paid_at: string | null }
export type PriceSource = 'base' | 'branch' | 'customer_list' | 'customer_branch'
export type OrderQuote = Pick<Service,'id'|'name'|'unit'|'quantity_precision'|'category'|'price'>&{price_source:PriceSource;quote_key:string;sort_order:number}
export type Intake={mode?:'lot'|'individual';color?:string;traits?:string;condition?:string;stains?:string;damage?:string;accessories?:string;instructions?:string}
export type OrderStep={at:string;state:OrderStatus;previous:OrderStatus|null;responsible:string|null;action:'received'|'edited'|'status'}
export type OrderItem = { receipt_code?:string;intake?:Intake; service_id?:string; position:number; service_name:string; article:string|null; unit:string; quantity:number; unit_price:number; quantity_precision?:number|null; commercial_price?:{source:PriceSource}|null }
export type DeliveryStatus = 'scheduled' | 'in_transit' | 'delivered' | 'failed'
export type Delivery = { revision:number;can_start:boolean;landmark?:string;instructions?:string;window_end?:string; branch_id?:string;branchName?:string; id: string; order_id: string; courier_id: string | null; direction: 'pickup' | 'dropoff'; contact_name: string; phone: string | null; address: string; scheduled_at: string; status: DeliveryStatus }
export type Sales = { day: string; sales: number; payments: number }

export const roles: Record<Role, string> = {
  owner: 'Administrador general', manager: 'Gerente', cashier: 'Cajero', operator: 'Operador', courier: 'Repartidor',
}

export type FinancialStatus='cancelled'|'historical'|'inconsistent'|'compensated'|'settled'|'no_charge'|'partial'|'unpaid'|'advance_covered'|'advance_partial'|'no_advance'
export type FinancialSummary={
  id:string;order_number:string;revision:number;currency:string;provisional:number
  invoice_id:string|null;invoice_number:string|null;document_status:'draft'|'issued'|null;invoice_total:number|null
  discount:number;tax:number;credits:number;applied:number;received:number;available:number;balance:number|null
  financial_status:FinancialStatus;can_edit:boolean;can_cancel:boolean;lock_reason:string|null
}
