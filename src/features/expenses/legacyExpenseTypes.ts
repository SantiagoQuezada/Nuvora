export type Expense={id:string;category:string;description:string;amount:number;date:string;notes?:string|null;branchName?:string}
export type ExpenseInput=Omit<Expense,'id'>
