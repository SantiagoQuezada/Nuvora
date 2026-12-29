# Delivery 2.2 · Cierre de contratos

La cotización y la confirmación envían el mismo arreglo de trayectos desde Schedule.tsx. Se incluyen las ventanas horarias y los datos de la visita. Si cambia el formulario durante la espera, se descarta la respuesta. El servidor verifica otra vez la oferta completa y solo acepta la firma vigente. Una clave de solicitud representa la misma instrucción aunque se pierda la respuesta.

## Reprogramación y recuperación

Se usa la vigencia aceptada (inicio y fin inclusivos, en Santo Domingo) del cargo original. El cierre administrativo de una tarifa para ventas nuevas no extingue lo contratado. El precio no se modifica al cambiar la agenda. Una fecha fuera del período requiere revisión, sin recotización automática. Los dos trayectos deben compartir vigencia y respetar la secuencia operativa.

## Cancelación y corrección

Antes de facturar y retirar, cancelar revoca el cargo pendiente. Si hubo retiro o documento, se exige propietario con MFA, decisión expresa y motivo registrado. Conservar mantiene el concepto existente. Retirar exige corregir previamente la línea emitida mediante los procedimientos autorizados. Un borrador debe descartarse antes. Los recorridos en tránsito requieren resolver primero la visita. Se conservan los trayectos completados. Un ajuste de precio parcial se gestiona en Facturación y se conserva el documento corregido. Nunca se presupone cuánto vale solo el retiro.

Los pagos, las devoluciones y las correcciones de Caja tienen su propia autorización. Cancelar un trayecto no escribe pagos, notas, movimientos ni cierres. Confirmar antes si el saldo a favor se aplicará o devolverá. El total de servicios de la orden puede diferir del documento con Delivery. El saldo exigible corresponde a la factura menos créditos y aplicaciones netas. El informe y el detalle usan billing_applied e invoice_credits. Los abonos parciales pertenecen al documento entero.

## Rendimiento

PostgreSQL local, datos sintéticos, planes EXPLAIN ANALYZE con buffers, dos bloques por versión en orden inverso, una lectura de calentamiento por bloque y diez mediciones. Mediana inferior en ms antes/después. En 10 000 servicios, tablero 38,55/39,43 y día 6,41/8,60. En 50 000, tablero 251,05/194,71 y día 9,06/8,55. La vista operativa es idéntica en ambas versiones. La variación diaria carece de tendencia consistente y se conserva la paginación sin índices adicionales.
