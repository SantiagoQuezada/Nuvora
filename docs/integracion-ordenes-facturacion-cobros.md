# Integración de órdenes, facturación y cobros

Base de revisión `d0852cd4e7031571e2a3d3e9f1521435d7655dab` de `facturacion-interna-y-cobros`. Incluye el rediseño de Facturación y la gestión de bajas de sucursales. La rama de trabajo es `integracion-ordenes-facturacion-cobros`.

## Mapa de las rutas financieras

| Entrada | Fuente y compatibilidad |
| --- | --- |
| `Workspace`, `Orders`, `OrdersPage`, `OrderActions`, `OrderEditor` | Las órdenes operativas se consultan como antes. El RPC `order_financial_statuses` decide saldos, estados y restricciones por lote. `paid_at` en la interfaz se usa en modo legado confirmado y en la demo antigua. |
| `BillingPage`, `BillingList`, `PaymentModal`, `DraftReview`, `CorrectionDialog` | `internal_billing` enruta los cobros revisados, la emisión previa revisión y las correcciones existentes. El listado de órdenes de Facturación incluye el mismo resumen que Órdenes. |
| `PaymentRegister`, `SalesDesk`, `SalesPanel` | `record_reviewed_payment`, `daily_sales` y `branch_daily_sales` son compatibilidad de lavanderías con el registro deshabilitado. La demo de Ventas sigue usando sus datos locales. |
| `Customers`, `Directory`, `CustomerHistory`, `OrderHistoryCard` | El directorio y el historial consultan el registro financiero habilitado. El historial incluye clientes archivados y toma los estados de la misma fuente que Órdenes. |
| `BillingReport`, `Expenses`, indicadores de Workspace | `billing_overview` agrega por moneda. El reporte se vuelve a cargar tras un movimiento. Los gastos consultan órdenes pagadas solo para modo legado. |
| `StaffActivity`, `UsersLayout`, `moduleRoutes`, `App` | La actividad y las métricas de personal integran los movimientos financieros. El identificador del evento evita duplicar registros en la auditoría. |
| Delivery y configuración | Las ramas y transiciones operativas permanecen en sus RPC actuales. Los impuestos preservan los snapshots de documentos. |

## Migraciones

1. `20261206001700_reviewed_collections.sql` revalida la revisión bajo el bloqueo de la orden. La clave idempotente permanece única por lavandería. Los cobros antiguos conservan su huella. Los nuevos guardan revisión y tipo junto con la cabecera. El motor exige el saldo exacto al liquidar, y la interfaz distingue rechazos definitivos de resultados inciertos.
2. `20261206001800_draft_lifecycle_and_terms.sql` ofrece contado o crédito. Solo propietario y gerente autorizan crédito, con vencimiento civil de Santo Domingo en el día actual o posterior. Editar una orden sin factura emitida ni cobros vigentes descarta el borrador en la misma transacción que reemplaza las líneas. El descarte explícito deja un evento con referencia a la orden y no consume folio. La huella de emisión cubre términos, revisión, moneda y anticipos. Un anticipo superior al total bloquea la emisión hasta resolver el excedente.
3. `20261206001900_commercial_orders_and_financial_status.sql` asigna un folio único por lavandería y conserva el UUID. El relleno histórico ordena por fecha de creación y UUID. Ejecutar esta migración en una transacción. Durante el relleno controla la exclusión mediante el bloqueo de tabla y desactiva temporalmente dos triggers de actualización que requieren contexto operativo. Solo se escribe el folio. La misma transacción restaura ambos triggers y aplica la restricción de unicidad.

El contrato base y su diagrama siguen en [Facturación interna](facturacion-interna.md). Se añadieron una secuencia por lavandería y un folio inmutable por orden. La orden conserva su relación uno a muchos con borradores históricos auditados y documentos, con un máximo de un borrador o factura vigente. `order_financial_statuses(shop,branch,ids)` acepta hasta 250 órdenes identificadas por UUID y devuelve `enabled` y `rows`. Devuelve solo sucursales autorizadas y distingue importe provisional, total emitido, crédito, fondos aplicados, recibido, fondos sin aplicar y saldo. El estado de pago se deriva de aplicaciones, no de una disminución causada por una nota de crédito.

## Alcance de esta entrega

- Cobro revisado, borradores y condición comercial, folios y estados compartidos de Órdenes y Facturación.
- La segunda entrega completa las operaciones múltiples, la reaplicación de fondos y los documentos de corrección. El estado de la verificación integral se registra en la matriz de aceptación.
- El núcleo actual retiene el bloqueo de edición mientras exista un pago confirmado, incluso si su neto fue devuelto por completo. Se requiere una política autorizada de cierre y desbloqueo antes de ampliar ese comportamiento.

## Evidencia

- `npm ci`, TypeScript y compilación de Vite en el checkout aislado.
- Reconstrucción desde cero y pruebas `internal_billing.sql` y `reviewed_orders.sql`. La segunda prueba cubre revisión obsoleta con cambio de cliente y de servicios al mismo total, liquidación incompleta, crédito, descarte y nuevo borrador, aplicación de anticipo, estados parciales y compensación.
- PostgreSQL 17 con dos conexiones. Un solo folio de factura al emitir simultáneamente, un solo cobro completo y rechazo del segundo abono cuando supera el saldo disponible.
- Restauración de una copia cifrada del 4 de diciembre. 118 órdenes numeradas, 107 cobros por RD$5,181, sin diferencias ni duplicados en la segunda importación. Corresponde a esa copia, no a una medición de la base actual.
- El entorno real queda pendiente de aprobación y de la verificación integral del flujo. Las migraciones de esta rama se ensayaron en local.

## Operaciones múltiples, recuperación y documentos

- `20261206002000` incorpora cobros de una o varias facturas y aplicación de fondos. Una cabecera sin ID de orden puede tener aplicaciones a muchas facturas del mismo cliente, moneda, empresa y sede. Los fondos reservados para una orden sin factura quedan fuera de la reaplicación. La clave de reaplicación y su respuesta se guardan en `nuvora_private.fund_applications`, con PK por lavandería y clave, FK al pago original y sin escritura directa de clientes.
- `20261206002100` incorpora consulta de resultado y cierre seguro de un intento. El navegador conserva únicamente el UUID por cuenta, lavandería y sucursal. El servidor devuelve el recibo original si hubo un cobro, o impide que un intento cerrado registre dinero tarde. `closed_collection_attempts` tiene clave compuesta por lavandería e intento y FK a sucursal.
- `20261206002200` instala las consultas por fecha, estado y método. Ventas muestra cartera, anticipos, historial y fondos disponibles. Los indicadores agregan por moneda y sucursal antes de paginar. Las listas consultan 26 registros para mostrar 25 y saber si hay otra página.
- `20261206002300` registra notas de crédito con varias líneas y asigna un comprobante independiente a las nuevas devoluciones. Las anulaciones aceptan reintentar la misma operación. Las correcciones conservan la factura, el pago y las líneas originales.
- `20261206002400` proyecta eventos financieros al registro de actividad mediante `audit_log.billing_event_id`, FK única al evento de origen. Las métricas de personal separan cobros de órdenes operativas. El historial del cliente usa el mismo resumen que Órdenes y muestra los fondos disponibles y los anticipos reservados por moneda.

Los comandos de escritura financiera se serializan por lavandería mediante un bloqueo transaccional, antes de bloquear órdenes y facturas. Esto prioriza coherencia entre cobros, crédito, reembolsos, cambios tributarios y reasignaciones. Las operaciones múltiples bloquean sus órdenes y facturas por identificador. Permanece pendiente medir latencia y rendimiento con varias cajas y datos representativos de una lavandería grande.

La descarga usa `pdfmake` y su fuente incorporada, cargados al pedir el PDF. TypeScript consume los tipos de `@types/pdfmake`. La exportación usa el contenido visible del documento, genera el archivo en el navegador y se puede imprimir en A4 u 80 mm. Los comprobantes internos conservan su origen y el formato térmico se pagina en hojas de 80 × 297 mm.

### Pruebas de la segunda entrega

- Reconstrucción desde cero en PostgreSQL 17 y regresión de órdenes, sucursales, delivery, actividad y cobros.
- Dos transacciones simultáneas verificaron que un reembolso no consume un saldo ya reaplicado.
- Las pruebas de lote validaron RD$15,000 en tres aplicaciones con un recibo, rechazo atómico de destino inválido, anulación, recuperación, reaplicación, una nota con dos líneas, recibo de devolución y sumas de Ventas.
- El ensayo de esquema sobre el respaldo cifrado del 4 de diciembre preservó 118 órdenes y 107 cobros por RD$5,181. La segunda importación creó cero duplicados.
- La base de producción requiere una aprobación aparte. Las pruebas de navegador usan identidades y movimientos sintéticos.

La [matriz de aceptación](aceptacion-ordenes-facturacion-cobros.md) enumera la evidencia disponible y las comprobaciones pendientes del archivo del usuario.

Las migraciones `20261206002500` y `20261206002600` añaden razón social y logo inmutable por documento, y un directorio autorizado para el historial de clientes archivados. Un cliente archivado conserva consultas sobre sus documentos previos. El alta de órdenes sigue rechazando un cliente archivado. Los totales por cliente se calculan una vez por cabecera y se separan por moneda.

La actualización de aplicación y las migraciones deben coordinarse porque las pantallas nuevas consultan RPC que aún no existen en la versión anterior. Si el despliegue de la interfaz falla después de aceptar cobros, conservar el registro y la protección de escritura antigua, detener los cobros y corregir hacia delante. No revertir pagos mediante el despliegue de una aplicación anterior.

La demo usa una cartera en memoria compartida entre Facturación y Ventas. Los fondos liberados por una nota de crédito pueden devolverse o aplicarse a otra factura del cliente de ejemplo. Reaplicar fondos conserva el cobro original. Recargar la demo restablece los datos de ejemplo.

`20261206002700` conserva la búsqueda de Ventas por nombre con o sin tildes y añade el filtro de estado operativo junto al estado de pago. El historial abre con la fecha de Santo Domingo y permite elegir otra fecha o intervalo. Los enlaces desde una orden buscan su documento sin restringirlo al día actual.
