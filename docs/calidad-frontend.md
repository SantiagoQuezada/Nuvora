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

## Alcance de la accesibilidad

Las pruebas de navegador comprueban cuatro tamaños de pantalla, navegación con teclado, apertura y cierre de diálogos, restauración del foco y ausencia de desbordamiento horizontal global. La inspección visual y los controles compartidos se complementan con los recorridos autenticados. La verificación exhaustiva con tecnologías de asistencia y una auditoría completa WCAG 2.2 AA siguen pendientes. Los módulos financieros mantienen sus reglas y pruebas existentes. Las pantallas heredadas de ventas sin libro financiero y algunos catálogos de configuración todavía pueden cargar sus conjuntos completos al acceder al módulo. ClamAV permanece pendiente de infraestructura propia.
