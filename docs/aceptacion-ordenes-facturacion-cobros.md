# Matriz de aceptación de órdenes, facturación y cobros

PASS indica evidencia local automatizada. NO EJECUTADA incluye casos parciales, pendientes de implementación o pendientes de una prueba completa. Los números corresponden a los casos 01–80 de la especificación.

| Casos | Estado | Evidencia o comprobación pendiente |
| --- | --- | --- |
| 01–03, 05–06 | PASS | Pruebas de líneas, edición, numeración, descarte y cobros sobre revisión anterior. |
| 04 | PASS | PostgreSQL rechazó emitir el borrador descartado tras editar la orden. Un borrador regenerado con la revisión vigente se emitió. |
| 07–10, 12 | PASS | Contado, crédito, vencimiento, permiso de cajero, emisión repetida y descarte. |
| 11, 13 | PASS | Folios únicos en emisión simultánea e inmutabilidad de la factura tras cambiar sus fuentes de datos. |
| 14–15, 17–18, 23 | PASS | Anticipo, aplicación sin doble ingreso, métodos combinados, liquidación incompleta rechazada y reintento. |
| 16, 19–22, 24, 26 | PASS | Abonos, límites, métodos, privacidad de referencias, doble clic, respuesta perdida y errores definitivos. Véase el detalle de la tanda de diez. |
| 25, 27 | PASS | Brave recuperó el recibo de un lote tras recargar. PostgreSQL 17 confirmó el bloqueo del segundo cobro y del abono excedente. |
| 28 | PASS | Dos conexiones de PostgreSQL comprobaron las cuatro combinaciones solicitadas y el saldo resultante. |
| 29–34 | PASS | Estado sin pago por nota parcial, compensación total, liberación, devolución, reaplicación y rechazo de una segunda devolución. |
| 35 | PASS | Se rechazó el exceso sobre el importe original y sobre el remanente acumulado. Se aceptó el remanente exacto. |
| 36–37 | PASS | Rechazo de exceder fondos y reversión de aplicaciones con recibo de origen. |
| 38 | PASS | Repetición de anulación del mismo lote, una sola anulación y rechazo con una devolución incompatible. |
| 39, 41–42 | PASS | Lote real con tres destinos, rechazo atómico por saldo y restauración de saldos al anular. |
| 40 | PASS | PostgreSQL rechazó lotes con destinos de otro cliente, moneda, sucursal o lavandería. No hubo cobros ni aplicaciones parciales. |
| 43–44 | PASS | PostgreSQL bloqueó la emisión con el anticipo excedente. Tras devolverlo, emitió una factura de cero sin crear un cobro. |
| 45–47 | PASS | Pruebas de cálculo, descuentos y revisión tributaria del registro existente. |
| 48 | PASS | PostgreSQL bloqueó edición y cancelación con un abono. Brave confirmó que las dos acciones se ocultan y se explica el motivo. |
| 49–50 | PASS | El operador avanzó una orden con abono sin alterar el resumen financiero. Una orden cancelada rechazó cobro y emisión sin dejar movimientos. |
| 51 | PASS | El directorio de historial conserva el cliente archivado y sus cobros. |
| 52–58 | PASS | Con rol autenticado, se verificaron el aislamiento por empresa y sucursal, usuarios inactivos o revocados, restricciones por rol y compatibilidad del cobro antiguo solo donde sigue habilitado. Evidencia en `branch_permissions.sql`. |
| 59 | PASS | Copia restaurada, importación repetida, importes conciliados e historial protegido. |
| 60, 64–65 | PASS | Reporte por fecha local, historial entre dos sedes sin sumar dos veces un cobro y descarte de una respuesta anterior al cambiar de sucursal. |
| 66 | PASS | Brave comprobó el cobro reflejado en Órdenes, Ventas, Facturación, Clientes, Dashboard, Gastos y Reportes con respuestas sintéticas. |
| 61–63 | PASS | Emisión con anticipo, eventos separados y agregación sin duplicar cobros por método o destino. |
| 67 | PASS | Tras liquidar la factura, reimprimir el primer recibo conservó su saldo histórico de RD$1,500. También se verificó la reimpresión tras una devolución y reaplicación. |
| 68 | PASS | Brave descargó factura, recibo, nota de crédito y devolución como archivos PDF con datos sintéticos. |
| 69 | PASS | Brave generó A4 y térmico con una factura de 64 filas y controles excluidos. |
| 70–72 | PASS | Se comprobó la interfaz financiera en ambos temas, en cinco anchos y con teclado. Las etiquetas y el estado inválido se verificaron en el árbol de accesibilidad de Brave. |
| 75 | PASS | Demo aislada con anticipo, crédito, emisión, validación de importes, abonos, cobro múltiple y correcciones. El navegador no contactó Supabase. |
| 73–74 | PASS | PostgreSQL verificó fecha, método, estado operativo, búsqueda sin tildes y paginación con conjuntos de 25 y 50 órdenes. |
| 76–77 | PASS | Proyección de auditoría sin duplicados y regresión de retiros, entregas y códigos. |
| 78 | PASS | Los 16 archivos SQL pasaron sobre PostgreSQL 17 aislado con el esquema íntegro y los sustitutos de Auth y Storage del repositorio. |
| 79 | PASS | Reconstrucción con PostgreSQL 17 y actualización de la copia restaurada. |
| 80 | PASS | Brave perdió la página tras el commit real y recuperó el recibo al reabrir. PostgreSQL conservó un cobro, un recibo y un evento. La escritura anterior siguió bloqueada. |

## Pendientes de implementación

La configuración permite guardar razón social y logo para documentos nuevos. El perfil fiscal avanzado y los cargos opcionales siguen pendientes. La demo usa memoria aislada y permite emitir facturas, registrar abonos y cobros múltiples, emitir notas de crédito, devolver, anular y reaplicar fondos. La demo se reinicia al recargar. La recuperación real funciona dentro del navegador que inició el cobro y no descubre automáticamente intentos de otro dispositivo.

La facturación fiscal, la pasarela y los cargos de delivery sin una tarifa registrada quedan fuera de este alcance contable interno.

## Tanda de diez casos

Las pruebas usaron datos sintéticos. PostgreSQL 17 ejecutó las pruebas de base de datos y Brave ejecutó la interfaz con respuestas HTTP controladas.

| Caso | Precondición y datos | Pasos y resultado esperado | Resultado real y evidencia |
| --- | --- | --- | --- |
| 11 | Dos borradores distintos de RD$2,000 en la misma sucursal | Emitir desde dos transacciones solapadas. Cada factura debe recibir su propio folio. | PASS. La segunda conexión esperó y ambos folios fueron distintos. |
| 13 | Factura emitida con cliente, servicio e imagen iniciales | Cambiar el nombre del cliente, el nombre y precio del servicio, el impuesto y los datos del emisor. Volver a consultar la factura. | PASS. El documento completo fue idéntico en `reviewed_orders.sql`. |
| 16 | Factura de RD$2,000 disponible para cobrar | Registrar RD$500, RD$800 y RD$700. Esperar tres cobros, tres recibos y saldo cero. | PASS. Saldos sucesivos de RD$1,500, RD$700 y RD$0 en `reviewed_orders.sql`. |
| 19 | Factura con RD$2,000 pendientes | Probar sobrepago, cero, negativo, NaN, infinito, fracción de tres decimales, desbordamiento y desglose nulo o vacío. | PASS. El servidor rechazó cada intento y no registró pagos. |
| 20 | Métodos de cobro configurados | Probar un método desconocido, uno histórico inactivo y una transferencia sin referencia. | PASS. Los tres intentos se rechazaron antes de guardar. |
| 21 | Cobro o devolución con referencia ingresada | Probar números completos y credenciales etiquetadas. Verificar que un identificador válido se muestre enmascarado. | PASS. Se rechazaron referencias sintéticas sensibles y el recibo válido solo mostró su sufijo. Pruebas `reviewed_orders.sql` y `batch_billing.sql`. |
| 22 | Modal de cobro con RD$500 válidos | Pulsar dos veces mientras la respuesta está pendiente. | PASS. Brave observó una sola solicitud inicial. |
| 24 | Servidor de prueba guarda el recibo y corta la respuesta | Reintentar con la misma clave y el mismo desglose. | PASS. Brave recuperó el recibo original. PostgreSQL también devolvió un único recibo al repetir la clave. |
| 26 | Modal activo y servidor de prueba devuelve validación y luego acceso denegado | Verificar que la validación permita corregir y que se pueda cancelar tras el rechazo de permisos. | PASS. Brave mantuvo editable el importe y permitió cerrar y volver a abrir. |
| 28 | Dos conexiones autenticadas al mismo ámbito con anticipos y facturas independientes | Solapar un cobro con crédito, emisión, devolución y aplicación de fondos. Revisar los saldos después de cada conflicto. | PASS. Las operaciones esperando el bloqueo se resolvieron sin interbloqueos. Los saldos de los escenarios quedaron en RD$1,500, RD$2,000, RD$1,600 y RD$1,700 respectivamente. |

## Segunda tanda de diez casos

Los casos SQL se ejecutaron en PostgreSQL 17. El navegador usó un servidor simulado con datos sintéticos para las pantallas autenticadas y bloqueó toda solicitud a Supabase en la demo.

| Caso | Precondición y datos | Pasos y resultado esperado | Resultado real y evidencia |
| --- | --- | --- | --- |
| 35 | Nota emitida de RD$50 por línea | Intentar exceder el valor original y el remanente. Confirmar que el remanente exacto se puede usar. | PASS. El exceso acumulado de RD$0.01 se rechazó y el importe exacto se aceptó. `batch_billing.sql`. |
| 48 | Orden pendiente con factura y abono | Abrir el detalle y comprobar el bloqueo. | PASS. Brave ocultó Editar y Cancelar y mostró el motivo. PostgreSQL rechazó ambas operaciones. |
| 60 | Factura emitida el 24 y cobro realizado el 26 en hora de Santo Domingo | Consultar el mismo período. | PASS. RD$800 facturados el 24 y RD$200 de cobros el 26. `batch_billing.sql`. |
| 64 | Tres pedidos en dos sedes con un cobro multifactura de RD$200 y otro de RD$50 | Consultar historial consolidado y por sucursal. | PASS. Tres pedidos y RD$250, distribuidos en RD$200 y RD$50. `batch_billing.sql`. |
| 65 | Solicitud de la sede Principal pendiente | Cambiar a Santiago y luego liberar la respuesta antigua. | PASS. Brave mantuvo los resultados de Santiago. |
| 66 | Factura con saldo de RD$1,500 y un abono previo | Liquidar desde Ventas. Consultar los siete módulos del caso. | PASS. Saldo cero, orden saldada, dos cobros en Dashboard y RD$2,000 recibidos en los totales. |
| 70 | Interfaz financiera en tema claro y oscuro | Abrir registros y el formulario de nota de crédito. Comprobar contraste de texto principal, secundario y acciones. | PASS. Contraste de al menos 4.5:1 en las combinaciones evaluadas. Capturas `facturacion-light.png` y `facturacion-dark.png`. |
| 71 | Ventas y Facturación con datos y formularios | Recorrer 320, 390, 768, 1024 y 1440 px. Comprobar el ancho de página y los formularios. | PASS. No hubo desplazamiento horizontal global ni recortes en el formulario verificado. |
| 72 | Diálogo de nota de crédito y diálogo de pago | Navegar con Tab, comprobar nombre accesible, campo inválido y Escape durante y fuera de un cobro. | PASS. El foco vuelve a la acción de origen al cerrar la nota. Escape conserva abierto el pago en curso. Verificación con el árbol de accesibilidad. |
| 75 | Orden de ejemplo de RD$2,000 y red de Supabase bloqueada | Rechazar un sobrepago, registrar RD$500 de anticipo, crear un borrador a crédito a siete días y emitirlo. | PASS. La revisión mostró RD$1,500 pendientes, la factura mostró el vencimiento y hubo cero solicitudes a Supabase. La tanda anterior verificó cobro múltiple y correcciones en la demo. |

## Cierre de regresión y recuperación

| Caso | Precondición y datos | Pasos y resultado esperado | Resultado real y evidencia |
| --- | --- | --- | --- |
| 78 | PostgreSQL 17 reconstruido con el bootstrap de CI, todas las migraciones y usuarios sintéticos | Ejecutar todos los archivos SQL. Crear y desactivar servicios, crear órdenes en dos sedes, editar y archivar un cliente, registrar y eliminar un gasto. Comprobar directorio, expediente, alta, acceso inicial, fotos, permisos y bajas de sucursal. | PASS. Pasaron 16 archivos SQL. `operational_regression.sql` conserva los importes de pedidos anteriores, los totales del cliente archivado y el ámbito de cada sede. Los fixtures de Auth y Storage cubren los contratos del repositorio. |
| 80 | Brave conectado a los RPC reales del PostgreSQL aislado. Factura de RD$2,000 y abono de RD$500 | Interrumpir la página después de confirmar el commit y antes de devolver la respuesta HTTP. Volver a Ventas y verificar el resultado. Probar el RPC anterior sobre una segunda orden. | PASS. La operación recuperó su recibo, con saldo RD$1,500, un pago, un recibo y un evento confirmado. La escritura por RPC anterior se rechazó. |
