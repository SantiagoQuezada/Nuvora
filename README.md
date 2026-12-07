# Nuvora

Sistema web para lavanderías con espacios separados por negocio. La primera versión incluye clientes, catálogo, pedidos, cobros registrados, retiros y entregas, ventas por fecha de cobro y cuatro roles.

## Desarrollo

Para probar la recuperación de cuentas en Supabase Auth, configura la URL del sitio y permite la ruta `/recuperar` del entorno. La Edge Function usa la URL del sitio por defecto. Puedes definir el secreto `NUVORA_RECOVERY_URL` con la URL completa de recuperación de ese entorno. Para entregar correos fuera del equipo de Supabase, configura un proveedor SMTP para el proyecto. Los límites de envío e intentos se mantienen en Supabase Auth.

Requiere Node.js 24. Instala las dependencias con `npm ci`. Si no existe `.env.local`, copia `.env.example` a `.env.local` y completa la clave publicable de Supabase. Ejecuta `npm run dev` para desarrollo y `npm run build` para verificar y compilar.

Las migraciones hasta `20261204003340_sales_methods.sql` están aplicadas al proyecto Nuvora. Los accesos de Windows comparten el servidor local. «Abrir Nuvora» abre la sesión real y «Ver diseño» abre la demostración. Configura las URL permitidas y el correo de Supabase Auth para cada ambiente.

## Flujo inicial

En una lavandería con un local, Nuvora asigna la sede automáticamente. El propietario puede abrir **Agregar sucursal**, indicar dirección, teléfono y horario y elegir de forma opcional un administrador activo. Al haber varias sedes, puede elegir una o consultar el consolidado. Para registrar una orden, un gasto o un usuario desde el consolidado, selecciona primero una sede. Desde Usuarios, **Asignar sucursales** permite cambiar el acceso de una cuenta existente. Las órdenes y entregas previas conservan su historial.

### Sucursales en desarrollo

La fase 1 crea una sucursal principal por lavandería. Las órdenes, los retiros y entregas, y los gastos existentes se asignan a esa sede. El catálogo y los clientes siguen perteneciendo a la empresa. Durante la transición, las altas de operaciones sin sucursal usan la principal. Las entregas heredan la sucursal de la orden.

La fase 1 mantiene las reglas de acceso anteriores. La activación de sucursales adicionales requiere los permisos de la fase 2. Para revertir el modelo en desarrollo, ejecutar `supabase/rollback/branch_model.sql` en una transacción antes de agregar sucursales adicionales. La reversión restaura la moneda guardada por la migración. El cambio a DOP no convierte los importes históricos.

1. Crea una cuenta, confirma el correo según la configuración de Supabase y registra una lavandería con su moneda ISO 4217.
2. Registra clientes y servicios. Crea pedidos, actualiza su estado y registra cobros.
3. Programa retiros y entregas. Para asignar un repartidor, el propietario debe haberle dado el rol de reparto desde Usuarios. Después de aplicar la nueva migración, genera el código al coordinar la entrega y comunícalo al cliente. El repartidor inicia el recorrido y confirma con el código que le facilita el cliente.
4. Abre Ventas para registrar cobros y Reportes como propietario o gerente para consultar el total cobrado y su evolución.

Los pagos se registran de forma manual. Cuando se habilita la facturación interna, se admiten anticipos, abonos, pagos completos y varios métodos en un mismo cobro. La [guía de facturación](docs/facturacion-interna.md) explica las reglas de acceso y el proceso de activación. La ruta `/vista-facturacion` usa datos de demostración en memoria. El historial visible muestra los 100 pedidos más recientes y la agenda hasta 200 movimientos. Los datos del equipo y los permisos están controlados por las políticas de cada lavandería en PostgreSQL.

## Validación y publicación

- `npm run build` comprueba TypeScript y compila la aplicación.
- Ejecuta `supabase/tests/reference_workflows.sql` en una base aislada con las migraciones aplicadas y sin datos de clientes. La prueba crea datos sintéticos, comprueba aislamiento, confirmación, reuso y bloqueo tras cinco intentos, y revierte los datos al terminar.
- Antes de habilitar los módulos nuevos en un ambiente compartido, revisa los cambios de permisos, conserva un respaldo comprobado y aplica las migraciones por orden. Para una prueba desde el teléfono fuera de la red local, sirve la aplicación por HTTPS y registra esa URL en Supabase Auth.
- Si la migración falla dentro de una transacción, revierte la transacción y conserva la versión previa. Si falla la aplicación tras activar los módulos, mantén las tablas y el historial, restaura la aplicación compatible con el esquema y prepara una migración correctiva. Conserva el bloqueo de confirmación directa mientras el código de entrega sea obligatorio.
- El control de longitud de contraseña del formulario debe complementarse con la configuración en Supabase Auth. La exigencia de MFA, las sesiones de producción, la retención de datos, la entrega automática de códigos, el análisis de seguridad en CI y la trazabilidad ASVS siguen pendientes.

Las siguientes etapas incluyen pedidos con varios servicios, sucursales, inventario, devoluciones, invitaciones y administración de personal, portal del cliente, notificaciones, rutas y facturación según el país.

La [integración de órdenes, facturación y cobros](docs/integracion-ordenes-facturacion-cobros.md) documenta operaciones múltiples, recuperación, comprobantes y pruebas de la rama de desarrollo.
