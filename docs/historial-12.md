# Historial por cliente · 1.2

La consulta autenticada customer_timeline usa el perfil 1.1 y las sucursales autorizadas. Una llamada devuelve perfil, resumen del ámbito, totales del filtro y hasta 20 órdenes. Las fechas corresponden a recepción en America/Santo_Domingo. El orden es estable por fecha e identificador. Al cambiar de ficha, ámbito, rol, página o filtros se descarta la selección de impresión.

Operadores consultan información operativa. Se excluyen identificación, estados y movimientos financieros, saldos y acceso a documentos comerciales. Repartidores sin acceso. La consulta de facturas y recibos usa las autorizaciones de Facturación. El comprobante de servicio es independiente de la factura. A4 y 80 mm usan la selección de la página actual.

El perfil conserva los saldos generales por moneda. El filtro muestra los documentos emitidos menos notas de crédito, deuda del auxiliar y recibos relacionados menos anulaciones y devoluciones. Cada recibo vinculado a varias órdenes se cuenta una sola vez por su importe completo. Aplicar un anticipo no genera un cobro nuevo. No se reconstruyen fechas ni nombres ausentes.

Launch usa el mismo icono del acceso. Skeleton conserva el contenedor de navegación. Los estados de espera se anuncian, respetan movimiento reducido y permiten recargar ante demora. Validación de roles y datos sintéticos en supabase/tests/support/customer_access.mjs y supabase/tests/supabase_close.mjs. Pruebas del recorrido en tests/e2e/workspace.spec.mjs.

Prueba local aislada con 10 000 y 50 000 órdenes, 100 y 500 facturas con cobros parciales, un cliente con 9 901 y 49 501 órdenes. Medianas respectivas de tres llamadas incluidas la serialización y conexión local ya abierta: página inicial 78/382 ms, búsqueda parcial 65/266 ms y pago parcial 70/103 ms. Las muestras no representan latencia de Internet.
