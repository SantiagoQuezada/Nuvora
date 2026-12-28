# Delivery 2.1 · Agenda de operaciones

Administración y gerencia usan el selector habitual de sucursal. Los indicadores cuentan servicios, no trayectos. Los filtros se aplican al trayecto operativo y los estados al resultado de ese ámbito. El menú permite consultar el historial y la orden sin salir del tablero. Horario local de Santo Domingo, fecha final inclusiva. Los atrasos se calculan al consultar, al vencer la ventana, o al vencer la cita para registros antiguos. Actualizar vuelve a consultar la agenda.

- El retiro requiere una orden recibida. La entrega espera a que la orden esté lista y termine el retiro. El flujo combinado crea dos registros relacionados, con responsables, ventanas y códigos independientes. La confirmación continúa a cargo del repartidor. El pago pertenece a Ventas.
- Reasignación, desasignación, incidencia, recuperación y cancelación requieren motivos. El historial privado conserva responsable, fecha, transición y cambios de horario y repartidor desde esta migración. Los intentos fallidos pueden reprogramarse. La cancelación conserva el historial e impide retomar el trayecto.
- delivery_view comprueba el alcance antes de buscar. delivery_action controla escrituras por sucursal, versión y estado, bloquea la orden y vincula el identificador de solicitud al actor y su contenido. El cliente guarda el UUID de la solicitud en la pestaña y al recargar verifica el resultado con la misma identidad. Un código de prenda solo sirve como criterio de búsqueda.
- El repartidor mantiene la consulta personal y puede iniciar, informar un fallo y validar el código. Operador y cajero carecen de permisos sobre la agenda. La carga indicada cuenta trayectos activos asignados en la sucursal, sin calcular rutas.
- Un retiro sin orden requeriría una solicitud previa con datos de contacto limitados, autorización por sucursal, caducidad y conversión atómica al recibir las prendas. Pendiente de autorización.

## Verificación y reversión

Ejecutar delivery_agenda.sql en la base sintética con el adaptador de empresa de CI. Las regresiones de sucursales, cuentas, paginación y código usan el canal autorizado. Playwright comprueba búsqueda, agenda y regreso desde la orden. La prueba visual aislada usa datos simulados y ambos temas. La evaluación manual con lector de pantalla queda pendiente.

En PostgreSQL local, EXPLAIN ANALYZE con búferes, tres muestras por consulta. Para 10 mil y 50 mil registros, respectivamente, la mediana del tablero con indicadores pasó de 71 y 858 ms a 78 y 354 ms. Con filtro de hoy, 8 y 19 ms después del ajuste. La página heredada sin indicadores tarda 12 y 58 ms. Se eliminó el ordenamiento global de trayectos mediante la relación indexada de la pareja.

Antes de publicar, restaurar el respaldo cifrado en PostgreSQL aislado, comparar huellas antes y después y comprobar las claves foráneas. Aplicar la migración incremental antes de actualizar el cliente. Verificar el SHA servido y la carga de recursos. Ante una falla, detener las escrituras de Delivery, conservar la auditoría y corregir mediante una migración hacia delante. La interfaz previa requiere escritura directa y no es compatible con el nuevo esquema. Para volver a la versión previa, restaurar y conciliar en un entorno aislado, validar operaciones posteriores y conmutar aplicación y base juntas con autorización.


## Cierre complementario 2.1 · PR #48

La migración 20261229110000_delivery_scope_recovery.sql reemplaza las funciones privadas existentes sin cambiar sus firmas, permisos o filas históricas. Un servicio es combinado si tiene dirección opuesta en el mismo grupo de lavandería, sucursal y orden. Un retiro ya realizado sigue confirmado al cancelar la entrega. Los servicios antiguos sin grupo se presentan como individuales, incluso si hay otra dirección para esa orden. La orden sigue siendo la fuente del estado de preparación.

Los indicadores se calculan en PostgreSQL. Sin asignar usa empty y Atrasados usa late. Los estados y la selección rápida se sustituyen al pulsar un indicador. El cambio de ámbito reinicia la página y descarta solicitudes, asignaciones, resultados y diálogos anteriores. Administración y repartidor muestran es-DO en America/Santo_Domingo. El navegador decide el aspecto de los campos nativos de fecha y hora.

En sessionStorage solo quedan los identificadores de cuenta, empresa, sede, objeto, operación y solicitud de la pestaña. La operación lookup de delivery_action se ejecuta con los mismos controles de acceso y bloqueo que la escritura, sin repetirla. Un resultado no confirmado permite volver a enviar los datos originales con la misma clave. Una respuesta pendiente nunca prueba que el servidor no ejecutó la operación. Si cambia el contenido y ya existe confirmación, se informa del resultado previo y se requiere una acción distinta para modificarlo. La pestaña debe conservar su almacenamiento y sesión. Si se cerró, buscar primero la orden. Sin acceso vigente no se entrega el resultado.

Una orden cerrada o que superó la recepción bloquea el retiro pendiente. Si está en tránsito, el responsable autorizado registra la incidencia antes de cancelar. En caso de suspensión se conserva al repartidor anterior en la auditoría, se retira su asignación y se reprograma con un repartidor vigente o sin asignar. Cambiar la asignación tras un fallo no genera otro intento fallido. Las reprogramaciones incompatibles se rechazan.

Pruebas sintéticas de referencia, agenda y sucursales, E2E firmado en Supabase desechable y Playwright. Dos conexiones compitieron por una clave y una versión. Dos asignaciones simultáneas con repartidores distintos y la misma revisión dejaron una sola asignación auditada. También se probó el conflicto de horario y de cancelación. La segunda recuperó el ID original o recibió P4092. La pérdida de respuesta se simuló después de ejecutar la escritura, con recarga, consulta y una sola creación. Restauración aislada del respaldo cifrado con 86 tablas y 1,216 filas. Verificadas 159 referencias y la huella íntegra de los 112 trayectos.

Medianas de tres mediciones de EXPLAIN ANALYZE con búferes en PostgreSQL local. Se usó la misma población para la función anterior y su reemplazo.

| Servicios | Tablero previo | Tablero actual | Día previo | Día actual |
|---|---:|---:|---:|---:|
| 10,000 | 107.9 ms | 73.3 ms | 20.9 ms | 18.0 ms |
| 50,000 | 548.9 ms | 481.1 ms | 40.0 ms | 56.9 ms |

El filtro diario de 50 mil servicios presentó mayor latencia. Se conserva el índice existente hasta tener una muestra más amplia. Para reversión, conservar el cliente y las definiciones previas de delivery_view, delivery_action y delivery_log. Retirar primero el cliente que utiliza lookup y restaurar las definiciones de 20261228110000 mediante una migración correctiva. Conservar las claves, la auditoría y las filas.
