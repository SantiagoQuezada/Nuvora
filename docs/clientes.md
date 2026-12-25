# Clientes · Fase funcional 1.1

## Directorio

El cliente pertenece a la lavandería. Al seleccionar sucursal cambian sus órdenes, la fecha de última orden y los importes según las sucursales permitidas. El directorio conserva la visibilidad empresarial de los contactos compartidos. La ficha y la edición se consultan bajo demanda. El listado prescinde del documento, de los importes y de campos de servicio privados. El historial sigue usando las consultas ya existentes.

La página contiene hasta 25 fichas. La búsqueda compara nombre sin distinguir tildes, teléfono normalizado, correo y documento sin separadores. El estado inicial muestra los activos. El orden es estable por nombre e identificador, con opciones de fecha de registro, última orden y número de órdenes. Cuando no hay fecha histórica de alta se presenta “Sin registro”. Los indicadores generales se calculan para la empresa y el ámbito de actividad autorizado, incluidos los contactos archivados. “Con órdenes este mes” usa la fecha de creación en America/Santo_Domingo. No se aplican umbrales comerciales de frecuencia o abandono.

El aviso por nombre, teléfono principal o alternativo y correo consulta toda la lavandería. Permite confirmar contactos compartidos. La clave única existente protege el documento activo por empresa y tipo. Un conflicto al reactivar conserva la ficha archivada. Editar exige la versión consultada. Las ediciones concurrentes que llegan con una versión anterior requieren volver a abrir la ficha.

## Permisos y contabilidad

Los RPC verifican la empresa, la membresía vigente y las sucursales permitidas. El administrador y el gerente pueden archivar y reactivar. El cajero puede registrar y editar. El operador tiene lectura y su ficha omite documento e importes. El repartidor carece de acceso al directorio. Queda para la revisión posterior de permisos precisar quién puede ver y exportar documentos completos, consultar saldos y autorizar reactivaciones. La visibilidad global preexistente de contactos se conserva. Evita anotar información médica o bancaria en las instrucciones.

La ficha autorizada usa los movimientos de facturas y notas de crédito para facturación neta, pagos menos anulaciones y devoluciones para cobro neto, los saldos de cuentas por cobrar para la deuda y la función existente de fondos libres y reservados para anticipos. Un anticipo aplicado conserva un solo cobro. Los importes se muestran por moneda, con DOP como moneda operativa. La ficha oculta el bloque si falta permiso o el libro está desactivado.

## Operación y pruebas

Aplicar una sola vez la migración incremental `20261224050000_customer_profile.sql` después de probarla en el respaldo restaurado. La migración agrega campos opcionales, revisión de ficha, índices y tres RPC. Si falla la instalación local, recuperar el índice de la versión anterior y conservar los datos y columnas agregados. Antes de volver a la interfaz anterior, comprobar que no se sobrescriban cambios de una ficha abierta en otra sesión.

Las pruebas SQL de `customer_profile.sql` comprueban filtros, páginas, duplicados, concurrencia y alcance. En Supabase temporal se prueban importes con pago y anticipo mixto y la edición concurrente. Playwright cubre la ficha, el formulario, la búsqueda por documento y el cambio de estado.

Medianas en PostgreSQL local con conjuntos sintéticos y tres ejecuciones por consulta, en ms:

| Clientes | Inicio con indicadores | Última página | Teléfono | Nombre sin tilde | Última orden | Correo |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 10.000 | 21 | 17 | 22 | 13 | 13 | 14 |
| 50.000 | 282 | 132 | 136 | 69 | 142 | 168 |

Los conjuntos de medición usan clientes sin órdenes. Las páginas de 25 filas transfirieron hasta 6.812 bytes JSON de respuesta en esas muestras. El rendimiento de una empresa con muchas órdenes por cliente depende también del volumen de actividad. Revisar los planes antes de añadir índices.

## Cierre complementario · accesos y concurrencia

Referencia anterior [a3f68c5](https://github.com/SantiagoQuezada/Nuvora/commit/a3f68c571b52174e083438d27d8f59347383754e). [PR de cierre #43](https://github.com/SantiagoQuezada/Nuvora/pull/43).

El permiso SELECT de tabla permitía al operador leer y filtrar por documento. INSERT y UPDATE de columnas permitían al administrador, al gerente y al cajero guardar por fuera del contrato. El permiso de columna también cuenta aunque falte el permiso global. El archivado directo se regía por la política histórica del administrador y el gerente. Los datos de prueba se generan en una base aislada.

### Evidencia por perfil

En la comparación se usaron cinco identidades sintéticas con rol PostgreSQL `authenticated`, sus membresías y sucursales. Se probaron lecturas y escrituras efectivas y luego se revirtió la transacción. La regresión de GoTrue/PostgREST utiliza sesiones firmadas independientes en Supabase temporal para comprobar el estado posterior. Cada par se lee **antes → después**.

| Perfil | Contacto compartido | Documento directo | Alta / edición directas | Búsqueda por documento | Ficha autorizada con documento |
| --- | --- | --- | --- | --- | --- |
| Administrador | Sí → Sí | Sí → Denegado | Sí → Denegadas | Sí → Sí | Sí → Sí |
| Gerente | Sí → Sí | Sí → Denegado | Sí → Denegadas | Sí → Sí | Sí → Sí |
| Cajero | Sí → Sí | Sí → Denegado | Sí → Denegadas | Sí → Sí | Sí → Sí |
| Operador | Sí → Sí | Sí → Denegado | Denegadas → Denegadas | Sí → Sin coincidencias | Oculto → Oculto |
| Repartidor | Sin filas → Sin filas | Sin filas → Denegado | Denegadas → Denegadas | Sin coincidencias → Sin coincidencias | Denegada → Denegada |

Las consultas a la tabla deben indicar las columnas de contacto permitidas. La proyección `customer_contacts` conserva RLS del invocador para las referencias existentes de ventas y catálogo. La función privada consulta el rol vigente en la misma empresa. El directorio histórico y por sucursal, la ficha, la selección de clientes, el historial y los buscadores de órdenes y entregas aplican la máscara al resultado y a las condiciones de búsqueda. La regresión revisa texto exacto, fragmentos, dígitos y separadores. Una coincidencia legítima con otro dato público como un teléfono sigue siendo posible.

El único canal de escritura para las cuentas de la aplicación es `customer_change`. Conserva la validación y las reglas de rol de la versión anterior. El administrador, gerente y cajero pueden crear y editar. Solo el administrador y el gerente pueden archivar o reactivar. No se modificaron las facultades de administración de la base de datos ni las reglas financieras. Los datos del contacto siguen compartidos en la misma empresa y la actividad usa las sucursales permitidas.

### Pruebas de escrituras simultáneas

Con dos conexiones a PostgreSQL local y distintas transacciones se comprobó mediante `pg_blocking_pids` que la segunda esperaba antes del primer commit. La coincidencia de nombre normalizado, correo o cualquiera de los dos teléfonos produjo un alta y un aviso `P4091`. La confirmación explícita permite compartir esos datos. Un mismo documento activo de igual tipo genera `23505` incluso con confirmación. La edición con una revisión anterior devuelve `P4090` y conserva la primera edición. Los bloqueos transaccionales se adquieren en orden determinista por compañía y contacto normalizado. La comprobación usa el aislamiento READ COMMITTED de las solicitudes normales. No se deduplican ni fusionan fichas históricas.

### Medición adicional con actividad

Se usó una transacción desechable con clientes sintéticos, órdenes, facturas emitidas y cobros parciales. Una orden por cada cien contactos más las primeras 25 fichas. Cada documento de RD$100 recibió RD$35 y quedó con RD$65 por cobrar. La ficha consultada validó esos importes en cada repetición. Medianas de tres solicitudes PostgreSQL con rol autenticado, en milisegundos.

| Fichas | Órdenes / facturas / cobros por conjunto | Inicio | Última página | Teléfono | Texto sin acento | Última orden | Correo parcial | Ficha con saldo |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10.000 | 125 de cada tipo | 27 | 15 | 18 | 15 | 22 | 14 | 7 |
| 50.000 | 525 de cada tipo | 134 | 80 | 77 | 57 | 143 | 91 | 10 |

En la muestra de 50.000 contactos, EXPLAIN ANALYZE con buffers de las consultas de apoyo mostró acceso por `customers_directory_email` para igualdad sobre lower(email) y lectura secuencial de 525 órdenes de la misma sede para agruparlas (0,52 ms). Los agregados por cliente sobre movimientos y saldos usaron índices de facturación existentes y tardaron 0,26 y 0,85 ms. La búsqueda por fragmentos con strpos sigue recorriendo candidatos. Estos tiempos excluyen la red y representan una actividad dispersa. Repetir con actividad concentrada y más órdenes antes de justificar nuevos índices.

### Despliegue

La migración incremental `20261224180000_customer_access_close.sql` reemplaza las definiciones de lectura y escritura y ajusta los permisos. Instala primero la migración y luego el cliente actualizado. Recarga las pestañas que conserven consultas directas al documento. Para recuperar, conserva el contrato de escritura protegido y utiliza un cliente compatible. Nunca restablezcas los permisos antiguos como mecanismo de recuperación.

La corrección visual se limita al botón de creación de Catálogo y a la exportación en Reportes en tema claro. Playwright espera a que aparezcan los controles y comprueba las reglas de contraste del recorrido autenticado en 390, 768 y 1440 px.
