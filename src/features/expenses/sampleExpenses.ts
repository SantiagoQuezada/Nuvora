import type {Expense} from './legacyExpenseTypes'
export const sampleExpenses: Expense[] = [
  { id: '1', category: 'Servicios', description: 'Factura de agua - Febrero', amount: 120.00, date: '2025-02-05', notes: 'Pago mensual servicio de agua' },
  { id: '2', category: 'Servicios', description: 'Factura de electricidad - Febrero', amount: 280.00, date: '2025-02-08', notes: 'Consumo de lavadoras y secadoras' },
  { id: '3', category: 'Suministros', description: 'Detergente industrial', amount: 95.00, date: '2025-02-10' },
  { id: '4', category: 'Suministros', description: 'Suavizante de ropa premium', amount: 65.00, date: '2025-02-10' },
  { id: '5', category: 'Mantenimiento', description: 'Revisión lavadora industrial #2', amount: 150.00, date: '2025-02-12', notes: 'Mantenimiento preventivo' },
  { id: '6', category: 'Personal', description: 'Pago empleado - Carlos', amount: 900.00, date: '2025-02-15' },
  { id: '7', category: 'Suministros', description: 'Bolsas y etiquetas de marcado', amount: 35.00, date: '2025-02-16' },
  { id: '8', category: 'Servicios', description: 'Internet y teléfono', amount: 89.00, date: '2025-02-18' },
  { id: '9', category: 'Mantenimiento', description: 'Reparación secadora #1', amount: 200.00, date: '2025-02-20', notes: 'Cambio de correa' },
  { id: '10', category: 'Transporte', description: 'Combustible delivery - semana 1', amount: 85.00, date: '2025-02-21' },
  { id: '11', category: 'Personal', description: 'Pago empleado - Ana', amount: 900.00, date: '2025-02-28' },
  { id: '12', category: 'Suministros', description: 'Ganchos y separadores', amount: 28.00, date: '2025-02-28' },
  { id: '13', category: 'Transporte', description: 'Mantenimiento moto delivery', amount: 120.00, date: '2025-02-25' },
];