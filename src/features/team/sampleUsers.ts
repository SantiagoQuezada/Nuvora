import type {AppUser} from './Users'
export const sampleUsers: AppUser[] = [
  { id: '1', name: 'Administrador Principal', email: 'admin@lavanderiamax.com', role: 'Administrador', status: 'Activo', lastLogin: '2025-02-25 08:30', initials: 'AP' },
  { id: '2', name: 'Carlos Ruiz', email: 'carlos.ruiz@lavanderiamax.com', role: 'Empleado', status: 'Activo', lastLogin: '2025-02-25 07:45', initials: 'CR' },
  { id: '3', name: 'Ana Meza', email: 'ana.meza@lavanderiamax.com', role: 'Empleado', status: 'Activo', lastLogin: '2025-02-24 18:20', initials: 'AM' },
  { id: '4', name: 'Pedro Castillo', email: 'pedro.castillo@lavanderiamax.com', role: 'Empleado', status: 'Inactivo', lastLogin: '2025-02-10 14:15', initials: 'PC' },
];