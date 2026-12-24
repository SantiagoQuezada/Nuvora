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
