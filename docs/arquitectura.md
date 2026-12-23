# Arquitectura de Nuvora

La aplicación conserva React, TypeScript, Tailwind CSS y Supabase. La unidad de aislamiento empresarial es `laundry_id`, con autorización por rol y sucursal comprobada por PostgreSQL. La interfaz emplea nombres en español. Los contratos históricos conservan sus identificadores.

## Directorios

```
src/
  app/                 Arranque, cuenta, rutas, navegación, datos y composición
  components/          Formularios, confirmación y feedback compartidos
  features/
    auth/              Sesión, recuperación, contraseña inicial y seguridad MFA
    settings/          Empresa y configuración
    branches/          Sucursales, ámbito y asignaciones
    team/              Usuarios y expedientes
    customers/         Directorio, edición e historial
    catalog/           Comercial, precios y beneficios
    orders/            Elaboración y gestión de órdenes
    billing/           Facturación, cobros, documentos y recuperación
    sales/             Presentación de ventas y reportes
    cash/              Turnos, movimientos, cierres y conciliación
    expenses/          Gastos y comprobantes
    delivery/          Retiro, reparto y entrega
  lib/                 Tipos comunes, conexión, formato y validaciones
tests/                 Regresiones unitarias de frontend
supabase/
  functions/           Edge Functions y utilidades compartidas en _shared/
  migrations/          Historial incremental aplicado por orden
  tests/               SQL, Node, Deno e integración; support/ para fixtures
docs/                  Referencias técnicas y evidencia histórica
.github/workflows/     Compilación y pruebas en entornos desechables
```

## Responsabilidades y contratos

- `App` resuelve la sesión y el flujo de acceso. `MfaSession` comprueba si una cuenta tiene un factor verificado e inicia el desafío correspondiente. `Account` carga la membresía y compone el área de trabajo. `moduleRoutes` autoriza la navegación visible según la matriz existente. `WorkspaceLayout` y `workspaceNavigation` gestionan la presentación de rutas.
- `AccountSecurity` gestiona los factores de la cuenta mediante `mfaApi`. `CompanySettings` compone esa sección y mantiene por separado la transferencia administrativa, que exige verificación propia. `supabase/functions/_shared/passwordPolicy.ts` comparte la política de longitud entre el frontend y la función administrativa.
- `workspaceApi` carga las entidades comunes mediante consultas paginadas. Cada API de una funcionalidad mantiene los nombres y parámetros de sus RPC. La función `result` centraliza errores de consultas. Los tipos son objetos de datos y formato monetario y de fecha vive en `lib/formatting`.
- Cada módulo tiene componentes visuales en PascalCase y utilidades, hooks y API en camelCase. Las dependencias de tipos usan `import type`. Comparte lógica existente cuando tenga los mismos contratos y semántica.
- Facturación recibe los enlaces de órdenes y devuelve enlaces a ventas. Caja y Gastos comparten solicitudes de recuperación por clave con una identidad persistida. Las reglas y montos financieros se determinan en PostgreSQL.
- Los datos de demostración viven en los módulos correspondientes y se componen desde `PreviewWorkspace`. Las rutas de prueba conservan sus mecanismos de datos sintéticos.

## Validación y mantenimiento

Las pruebas de `tests/auth.test.mjs` cubren las vistas de acceso, recuperación, contraseña inicial y seguridad de cuenta. `tests/architecture.test.mjs` verifica dependencias circulares de valor y archivos alcanzables desde `src/main.tsx`.

Una funcionalidad nueva se desarrolla dentro de `features` con su contrato de datos y componentes necesarios. Conserva los nombres RPC vigentes y añade migraciones incrementales para cambios de esquema. Usa imports explícitos y evita dependencias circulares.

Ejecuta `npm run build` y las pruebas específicas. TypeScript exige imports y parámetros utilizados. Las pruebas SQL de empresa única y permisos se ejecutan antes de adaptar el entorno sintético para las regresiones históricas.

Para desplegar, confirma el árbol de Git, los checks del último commit y la versión compilada. Los cambios de esquema requieren restauración del respaldo en un entorno aislado y comparación de registros. Conserva una copia del índice y los recursos de la aplicación habitual para su recuperación.

La política de acceso y los límites de Auth y Storage se documentan en [seguridad de Supabase](seguridad-supabase.md). Las instrucciones de inicialización y recuperación administrativa están en [administración empresarial](administracion-empresa.md).
