# Delivery 2.3 · Agenda del repartidor

La sucursal y la identidad se validan en PostgreSQL. La agenda devuelve doce trayectos por página y el nombre de la membresía activa. Los contadores abarcan el ámbito de sucursal seleccionado y el número de resultados refleja los filtros. Las visitas en curso preceden al resto. Horarios locales de Santo Domingo. La operación administrativa se actualiza al regresar a la pestaña o cada 45 segundos sin edición abierta.

## Confirmación y conectividad

Se conservan issue_delivery_code, complete_delivery y el bloqueo de la orden antes del trayecto. courier_confirm comprueba la cuenta, la asignación, el ámbito y la revisión. Una respuesta estable queda asociada al actor, solicitud y visita. Un segundo envío con la misma clave obtiene ese resultado. Cada corrección de un código rechazado usa una solicitud nueva. La consulta sin código reserva la clave que no llegó e impide que un envío tardío la consuma. El comprobante no incluye código, teléfono, dirección ni observaciones. No registrar payloads de confirmación en telemetría.

Solo se mantienen identificadores de recuperación en la sesión del navegador. Al perder conexión se retiran los datos de agenda y al recuperar se consulta al servidor. La revocación rige en PostgreSQL de inmediato. Una pantalla abierta puede demorar hasta su actualización para reflejarla. Sin conexión se mantiene la necesidad de consultar al servidor. Las incidencias se registran por el comando fail, con motivo y observación, y la sucursal conserva el control de la recuperación.

## Custodia y privacidad

Los códigos validan la visita correspondiente. El retiro del domicilio no equivale al ingreso físico en la sucursal. El traslado después del retiro se conserva como una diferencia operativa pendiente. En la entrega a la sucursal se deben contrastar el número de orden y las etiquetas de lote y prendas existentes. Antes de implementar una recepción adicional hay que autorizar quién escanea, quién acepta y cómo se trata un faltante o un rechazo. No se cambia el estado de lavado ni se registran operaciones financieras.

Historial personal de servicios completados o con incidente, limitado a identidad operativa de la visita, número de orden, sucursal, dirección del trayecto (retiro o entrega), estado y horario. El acceso directo y la página antigua del repartidor excluyen visitas terminadas. El histórico completo se conserva en la agenda administrativa.

## Evidencia reproducible

En PostgreSQL aislado con cinco repartidores y servicios repartidos por igual, diez lecturas tras dos de calentamiento. Mediana inferior (ms) para activos, día e historial. 10 000 servicios: 9.18, 16.92, 7.39. 50 000 servicios: 24.57, 28.95, 29.79. La página ordena los identificadores propios antes de cargar las direcciones. Sin índices adicionales.

En navegador local contra PostgreSQL sintético se revisaron 320, 390, 768 y 1440 px en ambos temas. Se comprobó desbordamiento y reglas automáticas de accesibilidad. Repasar con teclado: actualizar, cambiar de vista, abrir filtros, recorrer la tarjeta, iniciar, enfocar el código y volver a la agenda tras confirmar. La revisión física de llamadas y la lectura con un lector de pantalla real requieren dispositivo. No se habilita envío de SMS, geolocalización ni recaudación.
