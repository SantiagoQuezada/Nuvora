# Entrega de la integración financiera

La rama `integracion-ordenes-facturacion-cobros` parte de `d0852cd4e7031571e2a3d3e9f1521435d7655dab`. Los cambios de esta rama se pueden revisar en la [comparación de GitHub](https://github.com/SantiagoQuezada/Nuvora/compare/d0852cd4e7031571e2a3d3e9f1521435d7655dab...integracion-ordenes-facturacion-cobros).

## Hallazgos y cambios

| Hallazgo | Implementación y evidencia |
| --- | --- |
| A | Órdenes muestra el estado financiero y las acciones que devuelve `order_financial_statuses`. Se bloquean edición y cancelación cuando hay movimientos. |
| B | El servidor revisa la revisión y el saldo bajo bloqueo antes de guardar. PagoModal conserva la misma clave si el resultado es incierto. |
| C | Las migraciones 018 y 019 permiten descartar el borrador y regenerarlo tras editar. Las facturas emitidas permanecen cerradas a edición. |
| D | El borrador ofrece contado o crédito con vencimiento y exige revisión al cambiar las condiciones. |
| E | El resumen distingue pago parcial, orden saldada, compensación por crédito y anticipo. |
| F | La migración 021 permite consultar un recibo y cerrar un intento sin aceptar llegadas tardías. La clave de recuperación se vincula a la sesión y sucursal en el navegador. |
| G | La migración 020 valida y guarda en una transacción el cobro de varias facturas, con una cabecera y sus aplicaciones. |
| H | Ventas muestra fondos disponibles y anticipos reservados. Reaplicar un monto usa el cobro original. |
| I | Workspace vuelve a consultar el registro después de un movimiento. Reportes usa fechas de Santo Domingo, distingue emisión y dinero recibido, muestra días sin actividad en los gráficos y permite exportar CSV. |
| J | La migración 024 proyecta el evento financiero en Auditoría una sola vez y separa cobros de órdenes gestionadas. |
| K | La migración 028 rechaza patrones inequívocos de datos bancarios y credenciales. Los documentos muestran sufijos de referencias. |
| L | Ventas recupera sus tres indicadores, filtros por fecha, estado y método, búsqueda sin tildes, cartera y navegación independiente de Facturación. |
| M | Documentos internos con identidad del emisor, logo cuando se configura, condición, vencimiento, desglose y PDF de factura, recibo, nota y devolución. Se puede seleccionar el ancho imprimible en térmica. |
| N | GitHub Actions reconstruye PostgreSQL 17 y ejecuta las pruebas del repositorio. La matriz registra las pruebas locales de navegador, los ensayos de recuperación y la conciliación. |

## Esquema, contratos y archivos

- [Modelo ER y diccionario de datos](facturacion-interna.md).
- [Migraciones, funciones efectivas y alcance de los RPC](integracion-ordenes-facturacion-cobros.md).
- [Matriz de aceptación y evidencia por caso](aceptacion-ordenes-facturacion-cobros.md).
- Lista exacta con `git diff --name-status d0852cd...HEAD`. Las [migraciones SQL](../supabase/migrations) muestran sus cambios de tablas, restricciones y funciones. La única dependencia de aplicación añadida es `pdfmake`, con sus tipos de TypeScript para generar el PDF en el navegador.

## Corte y recuperación

1. Confirmar el SHA que se revisará y reconstruir el esquema en una base aislada. Comprobar la matriz y la ejecución de CI de ese SHA.
2. Obtener un respaldo cifrado reciente, verificar que se puede restaurar y conciliar por sucursal, moneda, método y fecha. El ensayo anterior usó la copia del 4 de diciembre con 118 órdenes y 107 cobros por RD$5,181. Si se autoriza un corte posterior, repetir la conciliación con datos de ese día.
3. Coordinar la aplicación y las migraciones pendientes en una ventana de corte aprobada. Antes de habilitar la escritura, probar sesión, permisos, recibo, conciliación y bloqueo del método antiguo en la lavandería correspondiente.
4. Si la aplicación se interrumpe después de un cobro, reabrir Ventas y verificar el intento, conservando la misma clave hasta que el servidor devuelva un recibo o confirme su cierre. La recuperación desde el mismo perfil del navegador se ensayó con un cobro guardado antes de la interrupción.
5. Si hay que volver atrás después de registrar cobros nuevos, detener su registro y recuperar la interfaz hacia delante sobre el registro actual. Preservar los recibos y eventos aceptados y mantener el bloqueo de la escritura antigua. Si se necesita restaurar la base tras una pérdida real, conciliar los movimientos posteriores al respaldo antes de reabrir el registro.

## Límites de la entrega

Las pruebas de interfaz usan datos sintéticos. El ensayo de recuperación conecta el navegador a los RPC reales del PostgreSQL aislado mediante un adaptador de prueba. La entrega no certifica la configuración ni la identidad del proyecto Supabase alojado de NuvoraLav. Los documentos son internos. La activación fiscal, las pasarelas bancarias, los cargos de delivery sin una tarifa registrada y la impresión en equipo físico requieren su propia verificación. El historial de intentos pendientes se recupera desde el navegador que conservó la clave; la detección en otro dispositivo sigue pendiente.

## Actualización de NuvoraLav

El 7 de diciembre de 2026 se aplicaron las migraciones 017–028 del commit `2536c58ad8303c9609f3ab89e0bdf6791d7bf322` en un solo registro de Supabase, `20261207141537 / financial_integration_2536c58`. Para una futura sincronización del historial, esas doce migraciones ya están cubiertas por ese registro y deben conciliarse antes de ejecutar otra actualización.

Se restauró un respaldo cifrado y se probó la actualización sobre esa copia antes de aplicar el cambio. La conciliación en NuvoraLav conservó 118 órdenes, 114 cobros y 114 recibos por RD$5,464. Las 118 órdenes recibieron numeración comercial. Las consultas de solo lectura con el rol autenticado devolvieron los indicadores y un recibo existente. La aplicación de Windows se preparó en una carpeta de versión separada para conservar los cambios locales de la instalación anterior.
