# Mantenimiento de Nuvora

## Integración continua

- Trabaja en una rama desde `main` y abre un PR. Financial checks se ejecuta para cada PR y cada push a `main`. Revisa el SHA del último commit, los jobs de compilación y análisis, secretos, las suites PostgreSQL y la integración de Supabase y navegador.
- Node se instala con `npm ci`, TypeScript usa comprobaciones estrictas y las pruebas de arquitectura comprueban imports circulares y archivos alcanzables. Conserva las versiones exactas y el lockfile de npm. Deno comprueba y audita el grafo de dependencias Edge. Dependabot controla npm y las acciones de GitHub. La rama de ClamAV conserva por separado las dependencias y pruebas de Python del candidato.
- Los tests de navegador utilizan únicamente el Supabase temporal del runner con una instalación sintética, credenciales generadas y recuperación mediante Mailpit. No se suben trazas, capturas ni credenciales. Las pruebas de PostgreSQL independientes mantienen el aislamiento de los datos financieros.
- Los workflows tienen permisos de lectura, acciones fijadas a SHA, límites de duración y cancelación de ejecuciones obsoletas. La lista de checks obligatorios en GitHub debe corresponder a los nombres efectivos de los jobs aprobados.

## Instalación y recuperación

1. Confirma que la rama y el SHA de GitHub corresponden a las validaciones aprobadas. Confirma el proyecto Supabase de destino y verifica sus versiones de migración y Edge.
2. Antes de modificar el esquema, crea un respaldo cifrado cuyo secreto esté bajo control del titular. Restaura el respaldo en PostgreSQL aislado, comprueba sus restricciones y aplica únicamente las migraciones pendientes. Compara conteos, saldos, comprobantes, permisos y versiones.
3. Comprueba explícitamente la capacidad de recuperación de la cuenta administradora y cualquier restricción nueva de acceso. Obtén autorización para el cambio de configuración si corresponde.
4. Despliega las migraciones incrementales y funciones Edge probadas. Conserva el código de la versión anterior de cada función, así como sus parámetros de autorización. Comprueba el resultado efectivo mediante consultas autorizadas.
5. Compila con `npm ci` y `npm run build`, URL y clave publicable de la instalación y `NUVORA_BUILD_SHA` igual al SHA integrado. Prueba el paquete en una ruta temporal, verifica el contenido de sus recursos y conserva la versión habitual anterior. Sustituye de forma atómica el índice de la instalación y verifica por HTTP su marcador `nuvora-build`.
6. Si falla el frontend, restaura el índice y recursos de la versión anterior. Si falla una función Edge, restaura su código autorizado anterior. Los cambios de esquema requieren una migración compensatoria revisada o una restauración autorizada que considere las operaciones posteriores al respaldo. Evita revertir registros históricos mediante una restauración que pierda operaciones ya confirmadas.

## Servicios y restricciones

Mantén Supabase y GitHub dentro del plan gratuito. El candidato antimalware requiere infraestructura propia. Los límites y controles no disponibles del plan Supabase se detallan en [Seguridad de Supabase](seguridad-supabase.md).
