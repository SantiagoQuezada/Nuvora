# Facturación interna y cobros

Nuvora registra facturas y recibos internos en DOP, en el ámbito de la lavandería y la sucursal seleccionada. Una orden admite un solo borrador o factura ordinaria vigente. Los anticipos se vinculan a la orden y se aplican al emitir. Registrar un cobro no cambia el estado operativo de la orden.

## Relaciones y controles

```mermaid
erDiagram
  LAUNDRIES ||--o{ BRANCHES : opera
  ORDERS ||--o{ INVOICES : documenta
  INVOICES ||--|{ INVOICE_ITEMS : contiene
  ORDERS o|--o{ PAYMENTS : vincula
  PAYMENTS ||--|{ PAYMENT_ITEMS : desglosa
  PAYMENTS ||--|| PAYMENT_RECEIPTS : conserva
  PAYMENTS ||--o{ PAYMENT_ALLOCATIONS : distribuye
  INVOICES ||--o{ PAYMENT_ALLOCATIONS : recibe
  PAYMENT_ALLOCATIONS ||--o{ PAYMENT_ALLOCATION_REVERSALS : revierte
  INVOICES ||--o{ CREDIT_NOTES : corrige
  CREDIT_NOTES ||--|{ CREDIT_NOTE_ITEMS : detalla
  PAYMENTS ||--o| PAYMENT_VOIDS : anula
  PAYMENT_ITEMS ||--o{ REFUNDS : devuelve
  SERVICES ||--o| SERVICE_TAX_RULES : configura
  TAXES o|--o{ SERVICE_TAX_RULES : define
  INVOICE_ITEMS ||--o| INVOICE_ITEM_TAXES : conserva
  INVOICES ||--o{ INVOICE_DISCOUNTS : aplica
  PAYMENTS ||--o{ FUND_APPLICATIONS : reutiliza
  LAUNDRIES ||--o{ CLOSED_COLLECTION_ATTEMPTS : protege
  BRANCHES ||--o{ CLOSED_COLLECTION_ATTEMPTS : acota
  BILLING_EVENTS o|--o| AUDIT_LOG : proyecta
```

- **Facturas.** PK UUID generada, FK compuesta a orden, cliente, sucursal y lavandería. La numeración y los datos del emisor son obligatorios al emitir. El total es subtotal menos descuentos más impuestos. Las líneas preservan cantidades, unidades y precios.
- **Cobros.** PK UUID generada, número e identificador de reintento únicos por lavandería, total positivo, moneda de tres letras, referencia a orden opcional en el modelo. Se requiere responsable para cobros manuales. Los históricos preservan la orden original sin asignar un responsable ficticio.
- **Desglose y aplicación.** El detalle se ordena por posición única en el cobro. Cada aplicación tiene un importe positivo. Las dos FK compuestas obligan a que cobro y factura compartan lavandería, sucursal, cliente y moneda. El recibo guarda un snapshot con PK y FK al cobro.
- **Ajustes.** Cada anulación tiene el cobro como PK. Las devoluciones apuntan al detalle original. Las notas de crédito apuntan a la factura y cada línea de crédito al concepto original. Motivo obligatorio. Las devoluciones requieren referencia e importe disponible. Los movimientos quedan en auditoría.
- **Impuestos y descuentos.** Una regla por servicio y lavandería. La tasa se conserva en el concepto emitido. Un descuento general y uno por concepto como máximo. El cálculo de emisión usa importes decimales y revalida los totales revisados.

Las declaraciones SQL de [Supabase](../supabase/migrations) son el diccionario normativo de campos, valores predeterminados y restricciones. Ventas registra anticipos por orden y distribuye un cobro único entre varias facturas del mismo cliente, lavandería, sucursal y moneda.

- **Reaplicaciones.** PK compuesta por lavandería y clave de operación, FK al cobro original. Los fondos disponibles se aplican sin crear otro ingreso. El registro conserva la huella de la solicitud y su respuesta.
- **Intentos cerrados.** PK compuesta por lavandería e intento, FK a sucursal. El cierre bloquea una solicitud que llega tarde tras confirmar la ausencia de un recibo.
- **Auditoría.** El identificador de evento financiero en la actividad tiene FK y restricción única. La proyección conserva al actor y la entidad del evento original.

## Acceso

| Acción | Propietario | Gerente asignado | Cajero asignado |
| --- | --- | --- | --- |
| Consultar, revisar, emitir y cobrar | Sí | Sí | Sí |
| Descontar, emitir nota de crédito, anular y devolver | Sí | Sí | |
| Configurar impuestos de la lavandería | Sí | | |

Las consultas y escrituras se validan en el servidor. El operador y el repartidor carecen de acceso al registro de facturación. Las tablas financieras tienen RLS y carecen de permisos de escritura directa para usuarios de la aplicación.

`internal_billing` recibe lavandería, sucursal, comando y parámetros. `draft_review` devuelve el importe revisado y su huella, que `issue` verifica antes de emitir. `collect` usa saldo esperado y clave de operación para reintentos. Los comandos de corrección e impuestos validan rol y documento o servicio dentro del ámbito permitido. `billing_overview` devuelve movimientos por día y moneda y distingue emisión, cobro, crédito, anulación y devolución.

## Verificación y activación

1. Confirmar que la aplicación publicada usa la rama revisada y que el proyecto tiene el esquema base de sucursales.
2. Conservar un respaldo cifrado reciente y ensayar la restauración. Comparar órdenes pagadas por sucursal, fecha, método, moneda e importe.
3. Aplicar únicamente las migraciones pendientes, en el orden del repositorio, hasta `20261206002800`. La funcionalidad requiere habilitación por lavandería.
4. En una ventana de corte, usar una sola transacción para bloquear temporalmente las escrituras de órdenes, importar los cobros históricos verificados, volver a conciliar y habilitar el registro para la lavandería. Si la comparación difiere, revertir la transacción.
5. Comprobar la sesión real en Ventas, Facturación, Historial y Reportes. Conservar evidencia de importación y verificación. Si aparecen fallos después de recibir cobros nuevos, detener las escrituras financieras y conservar el registro para una corrección hacia delante. Deshabilitar la vista por sí sola podría reabrir la ruta antigua de cobro.

En la copia restaurada, actualizada con el único pago adicional confirmado, se conciliaron 108 cobros de 118 órdenes por RD$5,286.00, sin diferencias ni duplicados en la segunda importación. PostgreSQL 17 confirmó con dos conexiones que el saldo y el número de factura no se duplican. Los documentos son internos. Cualquier integración fiscal con DGII requiere un alcance y una validación separados.
