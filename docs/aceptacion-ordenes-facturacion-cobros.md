# Matriz de aceptación de órdenes, facturación y cobros

PASS indica evidencia local automatizada. NO EJECUTADA incluye casos parciales, pendientes de implementación o pendientes de una prueba completa. Los números corresponden a los casos 01–80 de la especificación.

| Casos | Estado | Evidencia o comprobación pendiente |
| --- | --- | --- |
| 01–03, 05–06 | PASS | Pruebas de líneas, edición, numeración, descarte y cobros sobre revisión anterior. |
| 04 | PASS | PostgreSQL rechazó emitir el borrador descartado tras editar la orden. Un borrador regenerado con la revisión vigente se emitió. |
| 07–10, 12 | PASS | Contado, crédito, vencimiento, permiso de cajero, emisión repetida y descarte. |
| 11, 13 | NO EJECUTADA | Emisión de documentos distintos en paralelo e inmutabilidad tras cambiar todos los perfiles y logos. |
| 14–15, 17–18, 23 | PASS | Anticipo, aplicación sin doble ingreso, métodos combinados, liquidación incompleta rechazada y reintento. |
| 16, 19–22, 24, 26 | NO EJECUTADA | Falta ejecutar todas las variantes de límites, privacidad, doble clic y errores. La recuperación por recarga se probó en el caso de un lote. |
| 25, 27 | PASS | Brave recuperó el recibo de un lote tras recargar. PostgreSQL 17 confirmó el bloqueo del segundo cobro y del abono excedente. |
| 28 | NO EJECUTADA | Se probó la devolución en paralelo con una reaplicación de fondos. Quedan combinaciones de emisión y crédito. |
| 29–34 | PASS | Estado sin pago por nota parcial, compensación total, liberación, devolución, reaplicación y rechazo de una segunda devolución. |
| 35 | NO EJECUTADA | Una nota agrupada con una línea excedente se rechazó íntegramente. Faltan las demás variantes de límites. |
| 36–37 | PASS | Rechazo de exceder fondos y reversión de aplicaciones con recibo de origen. |
| 38 | PASS | Repetición de anulación del mismo lote, una sola anulación y rechazo con una devolución incompatible. |
| 39, 41–42 | PASS | Lote real con tres destinos, rechazo atómico por saldo y restauración de saldos al anular. |
| 40 | PASS | PostgreSQL rechazó lotes con destinos de otro cliente, moneda, sucursal o lavandería. No hubo cobros ni aplicaciones parciales. |
| 43–44 | PASS | PostgreSQL bloqueó la emisión con el anticipo excedente. Tras devolverlo, emitió una factura de cero sin crear un cobro. |
| 45–47 | PASS | Pruebas de cálculo, descuentos y revisión tributaria del registro existente. |
| 48 | NO EJECUTADA | PostgreSQL bloqueó edición y cancelación con un abono y devolvió ambas acciones deshabilitadas. Falta comprobar su presentación en el navegador. |
| 49–50 | PASS | El operador avanzó una orden con abono sin alterar el resumen financiero. Una orden cancelada rechazó cobro y emisión sin dejar movimientos. |
| 51 | PASS | El directorio de historial conserva el cliente archivado y sus cobros. |
| 52–58 | PASS | Con rol autenticado, se verificaron el aislamiento por empresa y sucursal, usuarios inactivos o revocados, restricciones por rol y compatibilidad del cobro antiguo solo donde sigue habilitado. Evidencia en `branch_permissions.sql`. |
| 59 | PASS | Copia restaurada, importación repetida, importes conciliados e historial protegido. |
| 60, 64–66 | NO EJECUTADA | Fechas distintas, historia multisucursal, cambio rápido de ámbito y actualización en cada módulo. |
| 61–63 | PASS | Emisión con anticipo, eventos separados y agregación sin duplicar cobros por método o destino. |
| 67 | PASS | Tras liquidar la factura, reimprimir el primer recibo conservó su saldo histórico de RD$1,500. También se verificó la reimpresión tras una devolución y reaplicación. |
| 68 | PASS | Brave descargó factura, recibo, nota de crédito y devolución como archivos PDF con datos sintéticos. |
| 69 | PASS | Brave generó A4 y térmico con una factura de 64 filas y controles excluidos. |
| 70–72 | NO EJECUTADA | Ventas se comprobó de 320 a 1440 px. Hay cobertura parcial del teclado, modo oscuro y otras pantallas. |
| 75 | NO EJECUTADA | Demo aislada con emisión, abonos, cobro múltiple y correcciones. Aún faltan los recorridos con el historial de clientes y recuperación tras cerrar la demo. |
| 73–74 | PASS | PostgreSQL verificó fecha, método, estado operativo, búsqueda sin tildes y paginación con conjuntos de 25 y 50 órdenes. |
| 76–77 | PASS | Proyección de auditoría sin duplicados y regresión de retiros, entregas y códigos. |
| 78 | NO EJECUTADA | Regresión integral de usuarios, servicios, clientes, gastos y sucursales en un entorno Supabase aislado. |
| 79 | PASS | Reconstrucción con PostgreSQL 17 y actualización de la copia restaurada. |
| 80 | NO EJECUTADA | Una actualización conservó el recibo de un cobro anterior, su saldo y una sola entrada de auditoría. Falta ensayar la interrupción con la aplicación en funcionamiento. |

## Pendientes de implementación

La configuración permite guardar razón social y logo para documentos nuevos. El perfil fiscal avanzado y los cargos opcionales siguen pendientes. La demo usa memoria aislada y permite emitir facturas, registrar abonos y cobros múltiples, emitir notas de crédito, devolver, anular y reaplicar fondos. La demo se reinicia al recargar. La recuperación real funciona dentro del navegador que inició el cobro y no descubre automáticamente intentos de otro dispositivo.

La facturación fiscal, la pasarela y los cargos de delivery sin una tarifa registrada quedan fuera de este alcance contable interno.
