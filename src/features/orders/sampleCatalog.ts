import type {Order,OrderStatus,Service} from '../../lib/models'
const catalog = [
  // Básico
  { name: 'Lavado básico', price: 10, category: 'Básico', unit: 'kg' },
  { name: 'Lavado + Secado', price: 18, category: 'Básico', unit: 'kg' },
  { name: 'Solo secado', price: 8, category: 'Básico', unit: 'kg' },
  { name: 'Planchado', price: 12, category: 'Básico', unit: 'prenda' },
  { name: 'Doblado y empacado', price: 6, category: 'Básico', unit: 'prenda' },
  // Especializado
  { name: 'Lavado en seco', price: 25, category: 'Especializado', unit: 'prenda' },
  { name: 'Ropa delicada', price: 22, category: 'Especializado', unit: 'prenda' },
  { name: 'Uniformes', price: 15, category: 'Especializado', unit: 'prenda' },
  { name: 'Ropa deportiva', price: 12, category: 'Especializado', unit: 'prenda' },
  { name: 'Trajes / ternos', price: 45, category: 'Especializado', unit: 'prenda' },
  { name: 'Ropa de cuero', price: 55, category: 'Especializado', unit: 'prenda' },
  { name: 'Vestidos de novia', price: 120, category: 'Especializado', unit: 'prenda' },
  // Hogar
  { name: 'Edredones', price: 35, category: 'Hogar', unit: 'pza' },
  { name: 'Mantas y frazadas', price: 28, category: 'Hogar', unit: 'pza' },
  { name: 'Cortinas', price: 40, category: 'Hogar', unit: 'paño' },
  { name: 'Alfombras pequeñas', price: 45, category: 'Hogar', unit: 'pza' },
  { name: 'Alfombras grandes', price: 80, category: 'Hogar', unit: 'pza' },
  { name: 'Colchonetas', price: 60, category: 'Hogar', unit: 'pza' },
  { name: 'Sábanas completas', price: 25, category: 'Hogar', unit: 'juego' },
  { name: 'Toallas', price: 8, category: 'Hogar', unit: 'pza' },
  // Tratamientos
  { name: 'Blanqueado', price: 15, category: 'Tratamientos', unit: 'prenda' },
  { name: 'Tratamiento de manchas', price: 20, category: 'Tratamientos', unit: 'prenda' },
  { name: 'Impermeabilización', price: 35, category: 'Tratamientos', unit: 'prenda' },
  { name: 'Lavado desinfectante', price: 18, category: 'Tratamientos', unit: 'kg' },
  { name: 'Aromatizado premium', price: 10, category: 'Tratamientos', unit: 'servicio' },
  // Extras
  { name: 'Lavado de zapatos', price: 20, category: 'Extras', unit: 'par' },
  { name: 'Lavado de mochilas', price: 18, category: 'Extras', unit: 'pza' },
  { name: 'Lavado de peluches', price: 18, category: 'Extras', unit: 'pza' },
  { name: 'Reparación de prendas', price: 25, category: 'Extras', unit: 'prenda' },
  { name: 'Devolución urgente', price: 30, category: 'Extras', unit: 'servicio' },
]
export const sampleServices:Service[] = catalog.map((item,index)=>({...item,id:String(index+1),active:true,unit:['kg','par'].includes(item.unit)?item.unit:'pieza'}))
const fixtures = [
  { id: '1', orderNumber: 'ORD-0001', customerId: '1', customerName: 'María García López', customerPhone: '987-654-321', services: [{ name: 'Lavado + Secado', quantity: 2, price: 18 }, { name: 'Planchado', quantity: 1, price: 12 }], status: 'Entregado', createdAt: '2025-02-20', estimatedDate: '2025-02-22', total: 48.00, paymentMethod: 'Efectivo', isPaid: true },
  { id: '2', orderNumber: 'ORD-0002', customerId: '2', customerName: 'Carlos Mendoza Ríos', customerPhone: '976-543-210', services: [{ name: 'Lavado en seco', quantity: 3, price: 25 }], status: 'Listo', createdAt: '2025-02-21', estimatedDate: '2025-02-23', total: 75.00, isPaid: false },
  { id: '3', orderNumber: 'ORD-0003', customerId: '3', customerName: 'Ana Torres Vega', customerPhone: '965-432-109', services: [{ name: 'Edredones', quantity: 2, price: 35 }], status: 'En proceso', createdAt: '2025-02-22', estimatedDate: '2025-02-24', total: 70.00, isPaid: false },
  { id: '4', orderNumber: 'ORD-0004', customerId: '5', customerName: 'Sofia Vargas Chávez', customerPhone: '943-210-987', services: [{ name: 'Lavado básico', quantity: 5, price: 10 }], status: 'Recibido', createdAt: '2025-02-22', estimatedDate: '2025-02-25', total: 50.00, isPaid: false },
  { id: '5', orderNumber: 'ORD-0005', customerId: '4', customerName: 'Luis Rodríguez Paz', customerPhone: '954-321-098', services: [{ name: 'Lavado + Secado', quantity: 1, price: 18 }, { name: 'Devolución urgente', quantity: 1, price: 30 }], status: 'En proceso', createdAt: '2025-02-23', estimatedDate: '2025-02-24', total: 48.00, isPaid: false },
  { id: '6', orderNumber: 'ORD-0006', customerId: '7', customerName: 'Patricia Lima Flores', customerPhone: '921-098-765', services: [{ name: 'Ropa delicada', quantity: 2, price: 22 }], status: 'Listo', createdAt: '2025-02-23', estimatedDate: '2025-02-25', total: 44.00, isPaid: false },
  { id: '7', orderNumber: 'ORD-0007', customerId: '9', customerName: 'Carmen Quispe Mamani', customerPhone: '987-123-456', services: [{ name: 'Planchado', quantity: 4, price: 12 }], status: 'Entregado', createdAt: '2025-02-21', estimatedDate: '2025-02-23', total: 48.00, paymentMethod: 'Yape/Plin', isPaid: true },
  { id: '8', orderNumber: 'ORD-0008', customerId: '6', customerName: 'Roberto Sánchez Díaz', customerPhone: '932-109-876', services: [{ name: 'Lavado básico', quantity: 3, price: 10 }, { name: 'Solo secado', quantity: 2, price: 8 }], status: 'Recibido', createdAt: '2025-02-24', estimatedDate: '2025-02-26', total: 46.00, isPaid: false },
  { id: '9', orderNumber: 'ORD-0009', customerId: '10', customerName: 'Fernando Alva Reyes', customerPhone: '976-234-567', services: [{ name: 'Lavado en seco', quantity: 2, price: 25 }], status: 'En proceso', createdAt: '2025-02-24', estimatedDate: '2025-02-26', total: 50.00, isPaid: false },
  { id: '10', orderNumber: 'ORD-0010', customerId: '1', customerName: 'María García López', customerPhone: '987-654-321', services: [{ name: 'Lavado + Secado', quantity: 3, price: 18 }], status: 'Listo', createdAt: '2025-02-24', estimatedDate: '2025-02-25', total: 54.00, isPaid: false },
  { id: '11', orderNumber: 'ORD-0011', customerId: '3', customerName: 'Ana Torres Vega', customerPhone: '965-432-109', services: [{ name: 'Lavado básico', quantity: 2, price: 10 }, { name: 'Planchado', quantity: 3, price: 12 }], status: 'Recibido', createdAt: '2025-02-25', estimatedDate: '2025-02-27', total: 56.00, isPaid: false },
  { id: '12', orderNumber: 'ORD-0012', customerId: '8', customerName: 'Diego Huaman Castro', customerPhone: '910-987-654', services: [{ name: 'Edredones', quantity: 1, price: 35 }], status: 'Recibido', createdAt: '2025-02-25', estimatedDate: '2025-02-27', total: 35.00, isPaid: false },
  { id: '13', orderNumber: 'ORD-0013', customerId: '5', customerName: 'Sofia Vargas Chávez', customerPhone: '943-210-987', services: [{ name: 'Trajes / ternos', quantity: 2, price: 45 }, { name: 'Blanqueado', quantity: 1, price: 15 }], status: 'En proceso', createdAt: '2025-02-25', estimatedDate: '2025-02-27', total: 105.00, isPaid: false },
  { id: '14', orderNumber: 'ORD-0014', customerId: '9', customerName: 'Carmen Quispe Mamani', customerPhone: '987-123-456', services: [{ name: 'Cortinas', quantity: 3, price: 40 }, { name: 'Sábanas completas', quantity: 2, price: 25 }], status: 'En proceso', createdAt: '2025-02-25', estimatedDate: '2025-02-28', total: 170.00, isPaid: false },
]
const statuses:Record<string,OrderStatus>={Recibido:'received','En proceso':'washing',Listo:'ready',Entregado:'completed'}
export const sampleOrderRows:Order[] = fixtures.map(order=>({
 id:order.orderNumber,customer_id:order.customerId,service_id:sampleServices.find(s=>s.name===order.services[0].name)!.id,
 quantity:order.services[0].quantity,total:order.total,status:statuses[order.status],
 created_at:order.createdAt+'T12:00:00',due_at:order.estimatedDate+'T16:00:00',paid_at:order.isPaid?order.estimatedDate+'T16:00:00':null,
 order_items:order.services.map((item,index)=>({position:index+1,service_name:item.name,article:null,unit:sampleServices.find(s=>s.name===item.name)?.unit??'pieza',quantity:item.quantity,unit_price:item.price})),
}))
