# Matriz de aceptación de órdenes, facturación y cobros

PASS indica evidencia local automatizada. NO EJECUTADA incluye casos parciales, pendientes de implementación o pendientes de una prueba completa. Los números corresponden a los casos 01–80 de la especificación.

| Casos | Estado | Evidencia o comprobación pendiente |
| --- | --- | --- |
| 01–03, 05–06 | PASS | Pruebas de líneas, edición, numeración, descarte y cobros sobre revisión anterior. |
| 04 | NO EJECUTADA | Regeneración de un borrador que ya quedó obsoleto antes de actualizar el sistema. |
| 07–10, 12 | PASS | Contado, crédito, vencimiento, permiso de cajero, emisión repetida y descarte. |
| 11, 13 | NO EJECUTADA | Emisión de documentos distintos en paralelo e inmutabilidad tras cambiar todos los perfiles y logos. |
| 14–15, 17–18, 23 | PASS | Anticipo, aplicación sin doble ingreso, métodos combinados, liquidación incompleta rechazada y reintento. |
| 16, 19–22, 24, 26 | NO EJECUTADA | Falta ejecutar todas las variantes de límites, privacidad, doble clic y errores. La recuperación por recarga se probó en el caso de un lote. |
| 25, 27 | PASS | Brave recuperó el recibo de un lote tras recargar. PostgreSQL 17 confirmó el bloqueo del segundo cobro y del abono excedente. |
| 28 | NO EJECUTADA | Se probó la devolución en paralelo con una reaplicación de fondos. Quedan combinaciones de emisión y crédito. |
| 29–34 | PASS | Estado sin pago por nota parcial, compensación total, liberación, devolución, reaplicación y rechazo de una segunda devolución. |
| 35 | NO EJECUTADA | Pruebas completas de crédito incorrecto sobre todos los límites de una nota agrupada. |
| 36–37 | PASS | Rechazo de exceder fondos y reversión de aplicaciones con recibo de origen. |
| 38 | PASS | Repetición de anulación del mismo lote, una sola anulación y rechazo con una devolución incompatible. |
| 39, 41–42 | PASS | Lote real con tres destinos, rechazo atómico por saldo y restauración de saldos al anular. |
| 40 | NO EJECUTADA | Se probó cliente distinto. Falta automatizar los casos de moneda, sucursal y lavandería distintas dentro del mismo lote. |
| 43–44 | NO EJECUTADA | Factura de cero y recorrido completo para devolver el exceso de un anticipo antes de emitir. |
| 45–47 | PASS | Pruebas de cálculo, descuentos y revisión tributaria del registro existente. |
| 48–50 | NO EJECUTADA | Matriz operativa completa y bloqueo de operaciones incompatibles. |
| 51 | PASS | El directorio de historial conserva el cliente archivado y sus cobros. |
| 52–58 | NO EJECUTADA | Hay pruebas de sucursales, facturación y cajero, pero falta terminar la matriz de permisos para todas las operaciones nuevas. |
| 59 | PASS | Copia restaurada, importación repetida, importes conciliados e historial protegido. |
| 60, 64–66 | NO EJECUTADA | Fechas distintas, historia multisucursal, cambio rápido de ámbito y actualización en cada módulo. |
| 61–63 | PASS | Emisión con anticipo, eventos separados y agregación sin duplicar cobros por método o destino. |
| 67 | NO EJECUTADA | Reimpresión del primer recibo después de los pagos posteriores. |
| 68 | PASS | Brave descargó factura, recibo, nota de crédito y devolución como archivos PDF con datos sintéticos. |
| 69 | PASS | Brave generó A4 y térmico con una factura de 64 filas y controles excluidos. |
| 70–72, 75 | NO EJECUTADA | Cobertura parcial de pantallas, teclado, modo oscuro y demo. Falta la demostración integral de correcciones. |
| 73–74 | PASS | PostgreSQL verificó fecha, método, estado y el límite de paginación con conjuntos de 25 y 50 órdenes. |
| 76–77 | PASS | Proyección de auditoría sin duplicados y regresión de retiros, entregas y códigos. |
| 78 | NO EJECUTADA | Regresión integral de usuarios, servicios, clientes, gastos y sucursales en un entorno Supabase aislado. |
| 79 | PASS | Reconstrucción con PostgreSQL 17 y actualización de la copia restaurada. |
| 80 | NO EJECUTADA | Ensayo de recuperación tras interrumpir la aplicación con nuevos cobros ya registrados. |

## Pendientes de implementación

La configuración permite guardar razón social y logo para documentos nuevos. El perfil fiscal avanzado y los cargos opcionales siguen pendientes. La demo usa una memoria aislada y demuestra emisión, abonos y cobro múltiple. Las correcciones y la recuperación después de cerrar el navegador requieren ampliar esa demo. La recuperación real funciona dentro del navegador que inició el cobro y no descubre automáticamente intentos de otro dispositivo.

La facturación fiscal, la pasarela y los cargos de delivery sin una tarifa registrada quedan fuera de este alcance contable interno.
