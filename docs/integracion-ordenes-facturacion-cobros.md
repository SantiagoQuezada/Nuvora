# Integración de órdenes, facturación y cobros

Base de revisión `d0852cd4e7031571e2a3d3e9f1521435d7655dab` de `facturacion-interna-y-cobros`. Incluye el rediseño de Facturación y la gestión de bajas de sucursales. La rama de trabajo es `integracion-ordenes-facturacion-cobros`.

## Mapa de las rutas financieras

| Entrada | Fuente y compatibilidad |
| --- | --- |
| `Workspace`, `Orders`, `OrdersPage`, `OrderActions`, `OrderEditor` | Las órdenes operativas se consultan como antes. El RPC `order_financial_statuses` decide saldos, estados y restricciones por lote. `paid_at` en la interfaz se usa en modo legado confirmado y en la demo antigua. |
| `BillingPage`, `BillingList`, `PaymentModal`, `DraftReview`, `CorrectionDialog` | `internal_billing` enruta los cobros revisados, la emisión previa revisión y las correcciones existentes. El listado de órdenes de Facturación incluye el mismo resumen que Órdenes. |
| `PaymentRegister`, `SalesDesk`, `SalesPanel` | `record_reviewed_payment`, `daily_sales` y `branch_daily_sales` son compatibilidad de lavanderías con el registro deshabilitado. La demo de Ventas sigue usando sus datos locales. |
| `Customers`, `Directory`, `CustomerHistory`, `OrderHistoryCard` | `customer_billing_totals` y `order_billing_summaries` agregan el registro. Aún está pendiente migrar todo el historial de cliente a un contrato compartido y cerrar sus caminos de compatibilidad. |
| `BillingReport`, `Expenses`, indicadores de Workspace | `billing_overview` agrega por moneda. El reporte se vuelve a cargar tras un movimiento. Los gastos consultan órdenes pagadas solo para modo legado. |
| `StaffActivity`, `UsersLayout`, `moduleRoutes`, `App` | Conservan navegación, roles y sucursales. `staff_activity_totals` y el mapa entre `audit_log` y `billing_events` requieren integración posterior. |
| Delivery y configuración | Las ramas y transiciones operativas permanecen en sus RPC actuales. Los impuestos preservan los snapshots de documentos. |

## Migraciones

1. `20261206001700_reviewed_collections.sql` revalida la revisión bajo el bloqueo de la orden. La clave idempotente permanece única por lavandería. Los cobros antiguos conservan su huella. Los nuevos guardan revisión y tipo junto con la cabecera. El motor exige el saldo exacto al liquidar, y la interfaz distingue rechazos definitivos de resultados inciertos.
2. `20261206001800_draft_lifecycle_and_terms.sql` ofrece contado o crédito. Solo propietario y gerente autorizan crédito, con vencimiento civil de Santo Domingo en el día actual o posterior. Editar una orden sin factura emitida ni cobros vigentes descarta el borrador en la misma transacción que reemplaza las líneas. El descarte explícito deja un evento con referencia a la orden y no consume folio. La huella de emisión cubre términos, revisión, moneda y anticipos. Un anticipo superior al total bloquea la emisión hasta resolver el excedente.
3. `20261206001900_commercial_orders_and_financial_status.sql` asigna un folio único por lavandería y conserva el UUID. El relleno histórico ordena por fecha de creación y UUID. Ejecutar esta migración en una transacción. Durante el relleno controla la exclusión mediante el bloqueo de tabla y desactiva temporalmente dos triggers de actualización que requieren contexto operativo. Solo se escribe el folio. La misma transacción restaura ambos triggers y aplica la restricción de unicidad.

El contrato base y su diagrama siguen en [Facturación interna](facturacion-interna.md). Se añadieron una secuencia por lavandería y un folio inmutable por orden. La orden conserva su relación uno a muchos con borradores históricos auditados y documentos, con un máximo de un borrador o factura vigente. `order_financial_statuses(shop,branch,ids)` acepta hasta 250 órdenes identificadas por UUID y devuelve `enabled` y `rows`. Devuelve solo sucursales autorizadas y distingue importe provisional, total emitido, crédito, fondos aplicados, recibido, fondos sin aplicar y saldo. El estado de pago se deriva de aplicaciones, no de una disminución causada por una nota de crédito.

## Alcance de esta entrega

- Cobro revisado, borradores y condición comercial, folios y estados compartidos de Órdenes y Facturación.
- Pendientes de implementación completa. Recuperación de cobros inciertos después de recargar el navegador, cobro multifactura, reaplicación de fondos, notas agrupadas y sus PDF, filtros y estadísticas de Ventas, auditoría unificada, verificación global de responsive y controles de CI.
- El núcleo actual retiene el bloqueo de edición mientras exista un pago confirmado, incluso si su neto fue devuelto por completo. Se requiere una política autorizada de cierre y desbloqueo antes de ampliar ese comportamiento.

## Evidencia

- `npm ci`, TypeScript y compilación de Vite en el checkout aislado.
- Reconstrucción desde cero y pruebas `internal_billing.sql` y `reviewed_orders.sql`. La segunda prueba cubre revisión obsoleta con cambio de cliente y de servicios al mismo total, liquidación incompleta, crédito, descarte y nuevo borrador, aplicación de anticipo, estados parciales y compensación.
- PostgreSQL 17 con dos conexiones. Un solo folio de factura al emitir simultáneamente, un solo cobro completo y rechazo del segundo abono cuando supera el saldo disponible.
- Restauración de una copia cifrada del 4 de diciembre. 118 órdenes numeradas, 107 cobros por RD$5,181, sin diferencias ni duplicados en la segunda importación. Corresponde a esa copia, no a una medición de la base actual.
- El entorno real queda pendiente de aprobación y de la verificación integral del flujo. Las migraciones de esta rama se ensayaron en local.
