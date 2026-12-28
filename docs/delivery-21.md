# Delivery 2.1 · Agenda de operaciones

Administración y gerencia usan el selector habitual de sucursal. Los indicadores cuentan servicios, no trayectos. Los filtros se aplican al trayecto operativo y los estados al resultado de ese ámbito. El menú permite consultar el historial y la orden sin salir del tablero. Horario local de Santo Domingo, fecha final inclusiva. Los atrasos se calculan al consultar, al vencer la ventana, o al vencer la cita para registros antiguos. Actualizar vuelve a consultar la agenda.

- El retiro requiere una orden recibida. La entrega espera a que la orden esté lista y termine el retiro. El flujo combinado crea dos registros relacionados, con responsables, ventanas y códigos independientes. La confirmación continúa a cargo del repartidor. El pago pertenece a Ventas.
- Reasignación, desasignación, incidencia, recuperación y cancelación requieren motivos. El historial privado conserva responsable, fecha, transición y cambios de horario y repartidor desde esta migración. Los intentos fallidos pueden reprogramarse. La cancelación conserva el historial e impide retomar el trayecto.
- delivery_view comprueba el alcance antes de buscar. delivery_action controla escrituras por sucursal, versión y estado, bloquea la orden y vincula el identificador de solicitud al actor y su contenido. El reintento idéntico recupera el resultado en el mismo formulario. Tras recargar, comprobar el número de orden antes de volver a programar. Un código de prenda solo sirve como criterio de búsqueda.
- El repartidor mantiene la consulta personal y puede iniciar, informar un fallo y validar el código. Operador y cajero carecen de permisos sobre la agenda. La carga indicada cuenta trayectos activos asignados en la sucursal, sin calcular rutas.
- Un retiro sin orden requeriría una solicitud previa con datos de contacto limitados, autorización por sucursal, caducidad y conversión atómica al recibir las prendas. Pendiente de autorización.

## Verificación y reversión

Ejecutar delivery_agenda.sql en la base sintética con el adaptador de empresa de CI. Las regresiones de sucursales, cuentas, paginación y código usan el canal autorizado. Playwright comprueba búsqueda, agenda y regreso desde la orden. La prueba visual aislada usa datos simulados y ambos temas. La evaluación manual con lector de pantalla queda pendiente.

En PostgreSQL local, EXPLAIN ANALYZE con búferes, tres muestras por consulta. Para 10 mil y 50 mil registros, respectivamente, la mediana del tablero con indicadores pasó de 71 y 858 ms a 78 y 354 ms. Con filtro de hoy, 8 y 19 ms después del ajuste. La página heredada sin indicadores tarda 12 y 58 ms. Se eliminó el ordenamiento global de trayectos mediante la relación indexada de la pareja.

Antes de publicar, restaurar el respaldo cifrado en PostgreSQL aislado, comparar huellas antes y después y comprobar las claves foráneas. Aplicar la migración incremental antes de actualizar el cliente. Verificar el SHA servido y la carga de recursos. Ante una falla, detener las escrituras de Delivery, conservar la auditoría y corregir mediante una migración hacia delante. La interfaz previa requiere escritura directa y no es compatible con el nuevo esquema. Para volver a la versión previa, restaurar y conciliar en un entorno aislado, validar operaciones posteriores y conmutar aplicación y base juntas con autorización.
