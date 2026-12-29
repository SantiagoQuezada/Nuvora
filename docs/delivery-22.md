# Delivery 2.2 · Cobertura por sucursal

En Delivery → Zonas y tarifas, elegir una sucursal. El propietario con MFA registra sectores, prioridad y, opcionalmente, un intervalo de distancia. Los kilómetros describen la cobertura manual. No se determina la ubicación del cliente. El historial conserva las revisiones.

Autorizar expresamente el servicio de Catálogo antes de activar cada precio DOP. Revisar su tratamiento fiscal y sus promociones, incluidos los beneficios generales. La tarifa de zona sustituye el precio base de ese servicio para esta línea. Las tres modalidades se configuran individualmente. Una cortesía requiere justificación. Las fechas corresponden a Santo Domingo. Una sede sin tarifas conserva el flujo anterior. Tras configurar tarifas, la falta de vigencia impide confirmar el precio.

PostgreSQL vuelve a cotizar al programar. El identificador del recorrido reúne los dos trayectos y enlaza una sola línea por documento. Se conserva el precio aceptado. Los servicios anteriores sin precio quedan sin importe. Corregir primero en Facturación si existe un documento bloqueante. Al retirar un servicio sin facturar se conserva la trazabilidad.

## Lectura del resumen

Programación y ejecución no registran ingresos. El resumen lee documentos, créditos y aplicaciones existentes. Los pagos parciales y anticipos se muestran a nivel de factura, sin prorratearlos arbitrariamente. Solo se reconoce el concepto liquidado al cubrir el saldo íntegro. Vincular gastos existentes identifica desembolsos y recuperaciones, sin generar otra salida de Caja.

## Validación aislada

Ejecutar delivery_commerce.sql con la instalación sintética de pruebas. Se revierte al terminar. La integración de Supabase usa un propietario con MFA y Playwright verifica las tres modalidades. Los datos sintéticos y las capturas no son configuración comercial de la instalación habitual.

Comparación local con EXPLAIN ANALYZE, tres lecturas por conjunto, mediana en ms antes/después. Para 10 000 servicios, tablero 480/532 y día 83/124. Para 50 000, tablero 1956/1338 y día 45.6/40.3. Hay variación por caché y carga. El tablero materializa la página de 16 filas antes de buscar el precio por recorrido. No se alteraron los filtros de agenda.
