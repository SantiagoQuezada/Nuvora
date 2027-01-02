# Custodia y diálogos · cierre complementario

La lista de sucursal valida las respuestas de custody_read antes de presentar acciones. stage es el estado de visita, arrived es la hora de recepción física. Los históricos pueden carecer de registro de custodia. El conteo inicial, la verificación posterior y la declaración original se consultan en la bitácora.

La modalidad combinada se identifica por el trayecto de entrega dentro del mismo recorrido y sucursal. La corrección conserva identificadores, documentos y eventos anteriores. Para resolver un rechazo se registra el conteo verificado en el evento de resolución.

Una operación pendiente conserva en sessionStorage un UUID asociado a cuenta, empresa y sucursal. Al recargar se consulta custody_result con la sesión actual. Un resultado vacío es indeterminado. Reintentar con los datos originales conserva el identificador. El servidor sigue comprobando firma y permisos. La recuperación depende de que la pestaña conserve su almacenamiento. No se guardan instrucciones, direcciones ni teléfonos.

Los diálogos utilizan la capa nativa de showModal y la hoja compartida dialog-system.css. Los formularios conservan sus validaciones y las notificaciones de estado siguen siendo no bloqueantes. Probar teclado, restauración del foco, formularios anidados, ambos temas y tamaños de 320 a 1920 px antes de publicar.

La migración incremental debe probarse sobre una restauración actual antes del despliegue. El frontend con recuperación necesita el RPC custody_result. Conservar la versión previa de la interfaz para reversión. Ante una incidencia, detener escrituras afectadas y aplicar una corrección incremental sin borrar eventos.
