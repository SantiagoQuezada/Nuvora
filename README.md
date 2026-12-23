# Nuvora

Sistema empresarial de lavandería para República Dominicana. Cada instalación corresponde a una empresa con un administrador general activo y sucursales opcionales. El personal recibe cuentas administrativas y permisos por rol y sucursal. La moneda principal es DOP y las operaciones comerciales usan America/Santo_Domingo.

## Desarrollo

Requiere Node.js 24. Ejecuta `npm ci`, copia `.env.example` a `.env.local` y configura la URL de Supabase y su clave publicable. Usa `npm run dev` para desarrollo y `npm run build` para compilar. El código fuente habitual está en este repositorio y la compilación instalada se identifica por su SHA.

El entorno local de Supabase se define en `supabase/config.toml`. Para inicializar una instalación vacía usa el procedimiento de [administración empresarial](docs/administracion-empresa.md). Las cuentas de empleados se gestionan desde Usuarios. El acceso público ofrece inicio de sesión y recuperación. Los administradores y gerentes configuran su autenticador en Empresa → Seguridad de la cuenta.

## Funcionalidades disponibles

- Empresa, sucursales, administración de personal y clientes.
- Catálogo, disponibilidad, listas de precios, descuentos, promociones y cupones.
- Órdenes, historial, retiro y entrega.
- Facturación interna, cobros, anticipos, créditos y devoluciones.
- Caja, turnos, movimientos, arqueos, cierres, gastos y conciliación.
- Reportes, configuración de empresa y recuperación de acceso.

El selector de sucursales permite operar una sede o consultar el consolidado según los permisos. La emisión de documentos fiscales y los servicios bancarios externos requieren su propia integración.

## Referencias

- [Arquitectura y convenciones](docs/arquitectura.md)
- [Administración empresarial y recuperación](docs/administracion-empresa.md)
- [Seguridad y configuración de Supabase](docs/seguridad-supabase.md)
- [Mantenimiento, integración y recuperación](docs/mantenimiento.md)
- [Facturación interna](docs/facturacion-interna.md)
- [Validación e integración financiera](docs/integracion-ordenes-facturacion-cobros.md)

Las pruebas SQL y la integración con Supabase desechable se ejecutan con el flujo de GitHub Actions Financial checks. Antes de aplicar migraciones, verifica una restauración aislada del respaldo, aplica la cadena histórica en orden y comprueba la conservación de datos. Los documentos de entrega anteriores conservan su contexto histórico.
