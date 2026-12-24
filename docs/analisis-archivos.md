# Escaneo privado de archivos

Este cambio constituye una implementación candidata para una infraestructura propia. Supabase alojado no incluye un motor antivirus. El administrador debe aprovisionar un servidor HTTPS bajo su control, con capacidad para ClamAV y los analizadores. La conexión queda pendiente de autorización de ese destino.

## Controles

1. Edge autentica y autoriza al usuario antes de admitir datos. Conserva el límite de tamaño y la comprobación preliminar existente.
2. Envía al escáner solamente los bytes, el MIME y el SHA-256 por HTTPS. La clave de servidor `NUVORA_SCANNER_TOKEN` se usa como secreto de Edge y del servicio. El escáner verifica la huella y devuelve su veredicto unido a esa misma huella.
3. ClamAV analiza los bytes con INSTREAM. Pillow verifica y decodifica imágenes limitadas a 20 millones de píxeles y un fotograma. pikepdf analiza la estructura del PDF, rechaza cifrado, advertencias, acciones activas y contenido incrustado, con límites de páginas, objetos, memoria y tiempo.
4. La inspección utiliza memoria aislada. Los archivos pendientes o rechazados carecen de ruta de lectura pública. Si el análisis o el motor fallan, la función devuelve error y no escribe el objeto. Los comprobantes confirmados conservan su mecanismo de idempotencia. Los nuevos logotipos necesitan un comprobante de inspección de vida corta emitido por una RPC de servicio.
5. El registro del escáner conserva el resultado de cada inspección. Los documentos históricos permanecen disponibles según sus políticas vigentes. La fotografía de empleado conserva su reemplazo expresamente autorizado.

## Despliegue privado

Construye el contenedor de `tools/file-scanner` y ejecuta ClamAV oficial con su base de firmas actualizada mediante FreshClam. La conexión al puerto 3310 es privada, pues el protocolo ClamD no autentica el cliente. Publica únicamente el endpoint `/scan` del servicio detrás de HTTPS y un proxy con límites de tamaño, espera y solicitudes.

Configura `SCANNER_TOKEN` con un valor aleatorio de al menos 32 caracteres, `CLAMD_HOST` y `CLAMD_PORT`. El servicio se enlaza por defecto a loopback. En contenedores puede enlazarse a una interfaz privada mediante `SCANNER_BIND`. Dimensiona y monitoriza almacenamiento de firmas, RAM, CPU, tiempo de análisis y actualización del motor.

Los secretos de Edge son `NUVORA_SCANNER_URL` y `NUVORA_SCANNER_TOKEN`. La integración rechaza una respuesta que no corresponda al SHA-256 enviado. El transporte HTTP está delimitado a la red sintética de Supabase local utilizada por CI. La instalación alojada requiere HTTPS.

Aplica la migración incremental después de ensayar restauración e integración en un ambiente desechable. Antes de activar el filtro en la aplicación habitual, verifica un servicio accesible desde Supabase, su autenticación, los resultados del motor, la integridad y la recuperación de comprobantes.

## Límites

ClamAV depende de las firmas disponibles y los formatos admitidos por su motor. No constituye una garantía absoluta contra malware desconocido. Los analizadores y el motor deben mantenerse al día. Un proxy seguro debe supervisar también la disponibilidad y antigüedad de firmas. Se rechaza contenido activo de PDF y estructuras que excedan el límite permitido.

Las pruebas generan documentos e imágenes sintéticas y el archivo estándar EICAR de prueba antimalware. No se necesitan archivos del negocio. Consulta los registros de los workflows File scanner checks y Financial checks.

La auditoría de Python detectó 78 avisos en Pillow 12.1.1. La actualización a 13.0.0 reduce el resultado a un aviso sin versión corregida, CVE-2026-137940 (operaciones aritméticas de ImageMath). El escáner admite exclusivamente PNG, JPEG y WebP y no usa ImageMath. El check de auditoría conserva el fallo visible hasta que exista una corrección y el candidato permanece en borrador.

- [Protocolo INSTREAM de ClamAV](https://docs.clamav.net/manual/Usage/ClamdProtocol.html)
- [Contenedores y firmas de ClamAV](https://docs.clamav.net/manual/Installing/Docker.html)
- [Límites del runtime de Supabase](https://supabase.com/docs/guides/functions/limits)
