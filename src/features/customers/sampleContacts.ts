export const sampleContacts = ([
  { id: '1', name: 'María García López', phone: '987-654-321', email: 'maria.garcia@email.com', address: 'Av. Arequipa 1234, Miraflores', createdAt: '2025-01-15', totalOrders: 12, totalSpent: 540.00 },
  { id: '2', name: 'Carlos Mendoza Ríos', phone: '976-543-210', email: 'carlos.mendoza@email.com', address: 'Jr. Cusco 567, San Isidro', createdAt: '2025-01-20', totalOrders: 8, totalSpent: 320.00 },
  { id: '3', name: 'Ana Torres Vega', phone: '965-432-109', email: 'ana.torres@email.com', address: 'Calle Los Pinos 890, Surco', createdAt: '2025-02-01', totalOrders: 15, totalSpent: 780.00 },
  { id: '4', name: 'Luis Rodríguez Paz', phone: '954-321-098', email: 'luis.rodriguez@email.com', address: 'Av. Javier Prado 2345, San Borja', createdAt: '2025-02-10', totalOrders: 5, totalSpent: 185.00 },
  { id: '5', name: 'Sofia Vargas Chávez', phone: '943-210-987', email: 'sofia.vargas@email.com', address: 'Jr. Amazonas 678, Jesús María', createdAt: '2025-02-15', totalOrders: 20, totalSpent: 1120.00 },
  { id: '6', name: 'Roberto Sánchez Díaz', phone: '932-109-876', email: 'roberto.sanchez@email.com', address: 'Av. Brasil 3456, Pueblo Libre', createdAt: '2025-02-20', totalOrders: 7, totalSpent: 265.00 },
  { id: '7', name: 'Patricia Lima Flores', phone: '921-098-765', email: 'patricia.lima@email.com', address: 'Calle Las Magnolias 123, La Molina', createdAt: '2025-03-01', totalOrders: 10, totalSpent: 480.00 },
  { id: '8', name: 'Diego Huaman Castro', phone: '910-987-654', email: 'diego.huaman@email.com', address: 'Av. Universitaria 4567, Los Olivos', createdAt: '2025-03-05', totalOrders: 3, totalSpent: 95.00 },
  { id: '9', name: 'Carmen Quispe Mamani', phone: '987-123-456', email: 'carmen.quispe@email.com', address: 'Jr. Lampa 789, Lima Centro', createdAt: '2025-03-10', totalOrders: 18, totalSpent: 920.00 },
  { id: '10', name: 'Fernando Alva Reyes', phone: '976-234-567', email: 'fernando.alva@email.com', address: 'Av. Colonial 890, Callao', createdAt: '2025-03-15', totalOrders: 6, totalSpent: 210.00 },
]).map((row,i)=>({...row,document_no:'',district:'',lastOrder:i<8?new Date().toISOString():'2025-02-25T14:00:00Z'}))