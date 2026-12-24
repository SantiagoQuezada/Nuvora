# Calidad del frontend · Fase 5

El punto de partida es `e37dcbae5bb1779fc893e345c4974f268fa154d4`. La aplicación cargaba clientes, servicios, órdenes y entregas completas antes de abrir el módulo. Las tablas de Órdenes e Historial paginaban después de transferir los datos. El paquete inicial incluía también el área de trabajo y las vistas de demostración.

## Cambios

- Carga diferida del área autenticada, los módulos y las demostraciones. Los PDF siguen siendo recursos diferidos.
- Consultas por sucursal y páginas de 25 para Órdenes y Clientes, de 20 para Historial y Delivery. Los buscadores consultan el servidor, cancelan solicitudes obsoletas y limitan los resultados. La selección de clientes del catálogo utiliza el mismo buscador. Los indicadores mantienen el ámbito autorizado y los filtros financieros de Órdenes reutilizan `order_financial_statuses`.
- Contraste de textos, controles más amplios, encabezado adaptable, foco visible, navegación por teclado, diálogo de clientes nativo, filtros alineados y respeto del movimiento reducido. Se eliminan las animaciones continuas decorativas.
- La caché de indicadores de clientes vive en memoria y se invalida al modificar registros o cambiar de ámbito. Las mutaciones conservan la confirmación del servidor.

## Medición local

PostgreSQL aislado, tres tablas con el mismo número de registros sintéticos. El recorrido anterior de tres colecciones se midió de forma secuencial, excluyendo servicios y las consultas financieras adicionales. Las consultas optimizadas son la primera página de Órdenes con estado financiero y los indicadores. Los bytes son JSON serializado por el cliente de pruebas. Se canceló el recorrido antiguo completo en volúmenes superiores de acuerdo con el límite de recursos del equipo.

| Registros por tabla | Antes | Después | Bytes después |
| --- | --- | --- | --- |
| 1.000 | 15 consultas, 1.293.018 bytes, 21.888 ms | 2 consultas, 90 ms | 26.489 |
| 10.000 | Recorrido completo no medido | 2 consultas, 212 ms | 26.492 |
| 50.000 | Recorrido completo no medido | 2 consultas, 943 ms | 26.492 |

La primera página del directorio de 50.000 clientes devolvió 25 registros en 746 ms. Estas mediciones locales son orientativas para la instalación, su hardware y su conjunto sintético. El índice existente de órdenes por sucursal y fecha aparece en el plan con ordenación incremental. Se conservan los índices existentes.

## Estabilización de Fase 6

Órdenes, Clientes e Historial ocultan los resultados anteriores mientras se resuelve la consulta vigente. Las respuestas tardías no pueden sustituir la página actual. El filtro financiero conserva la clasificación existente y reutiliza la autorización de una sucursal explícita. En el ámbito consolidado consulta el conjunto autorizado de sucursales sin repetir la comprobación para cada orden.

En PostgreSQL aislado, 10.000 y 50.000 órdenes sintéticas devolvieron páginas profundas de 25 resultados en 42 y 172 ms antes del ajuste de autorización. Las búsquedas por número de orden y nombre sin tilde devolvieron un resultado en ambos volúmenes. El filtro `no_advance` para 50.000 órdenes tardó 15,49 s con la función anterior y 1,82 s con el ajuste, con 50.000 coincidencias y 25 registros de primera página en ambas mediciones. Son mediciones puntuales de laboratorio. La carga histórica completa no terminó dentro del límite de 20 s.

Playwright registra hallazgos de axe por módulo, tamaño y tema para la sesión sintética del propietario. El recorrido también cubre la sustitución de una búsqueda de Órdenes con respuesta demorada. La integración de Supabase comprueba un anticipo mixto, el reintento concurrente con la misma clave, el saldo del recibo y la emisión posterior.

La prueba móvil local usa CPU limitada 4×, latencia de 150 ms y 200 kB/s de descarga. Registra carga, LCP, CLS, memoria, recursos y duración de interacciones observadas. Los datos de laboratorio presentan variación por carga del equipo y la muestra de interacción no se presenta como INP de campo. La prueba usa la pantalla de inicio de sesión y la demo local de Órdenes. No incluye el tiempo de autenticación sobre el proyecto habitual.

El generador de PDF produjo facturas y recibos sintéticos de 30 líneas en A4 y 80 mm. Se comprobaron dimensiones, encabezados repetidos, numeración y totales de las últimas páginas. La revisión utiliza archivos digitales.

Sigue pendiente la validación manual con lector de pantalla, una prueba en impresora térmica física y la automatización en navegador de las operaciones financieras que todavía se cubren mediante SQL o RPC.

## Alcance de la accesibilidad

Las pruebas de navegador comprueban cuatro tamaños de pantalla, navegación con teclado, apertura y cierre de diálogos, restauración del foco y ausencia de desbordamiento horizontal global. La inspección visual y los controles compartidos se complementan con los recorridos autenticados. La verificación exhaustiva con tecnologías de asistencia y una auditoría completa WCAG 2.2 AA siguen pendientes. Los módulos financieros mantienen sus reglas y pruebas existentes. Las pantallas heredadas de ventas sin libro financiero y algunos catálogos de configuración todavía pueden cargar sus conjuntos completos al acceder al módulo. ClamAV permanece pendiente de infraestructura propia.
