# Seguridad de PostgreSQL y Supabase

## Configuración

`supabase/config.toml` describe la instalación local. PostgreSQL 17 y la API con `public` y `graphql_public` permiten probar los contratos de Nuvora. El registro público y las sesiones anónimas están deshabilitados localmente. Auth administra las confirmaciones de correo y el segundo factor TOTP.

En el proyecto habitual, la API rechazó el esquema `nuvora_private`. Se verificó el registro público y anónimo desactivados, el proveedor de correo habilitado y la confirmación de correo activa. El panel informa JWT de 3600 segundos, rotación con detección de reutilización y tolerancia de 10 segundos. El límite de autenticación es 30 solicitudes por IP cada cinco minutos, la verificación 30 y la renovación 150. CAPTCHA y comprobación de contraseñas filtradas están desactivados.

TOTP está habilitado, con máximo de 10 factores, y las sesiones AAL1 con factores pendientes se limitan a 15 minutos. Al revisar la base se contaron cero factores verificados del administrador y cero entradas en `auth.audit_log_entries`. El panel muestra la auditoría de base desactivada. El plan gratuito limita la configuración de sesiones por duración, inactividad, sesión única y comprobación de contraseñas filtradas. Una alternativa local es un cierre por inactividad en la interfaz, como control de comodidad complementario a la revocación de permisos desde PostgreSQL.

El panel mostró Site URL `http://localhost:3000`, lista de redirecciones vacía y SMTP propio desactivado. El correo predeterminado tiene límites de entrega. La reautenticación reciente para cambiar contraseñas está desactivada y no se exige una clase de caracteres en Auth. El panel ocultó el mínimo de longitud. La aplicación exige 12 caracteres en el cambio inicial. Los cambios de configuración que afecten sesiones o recuperación requieren aprobación explícita.

## Privilegios

Los roles web ya no reciben permisos predeterminados sobre los objetos creados por `postgres` en los esquemas de aplicación. Las migraciones futuras deben conceder explícitamente los permisos de cada tabla, rutina y secuencia. El rol administrado `supabase_admin` conserva los valores del proveedor y no es el propietario de los objetos de Nuvora.

`service_role` tiene las cuatro RPC utilizadas para inicializar la empresa o provisionar personal. Las funciones Edge usan el token de la persona para verificar acceso a las reservas de comprobantes y a las fotos. El cliente administrativo se utiliza para la operación de Auth o Storage que sigue a esa autorización. Los cargos, facturas, devoluciones y ajustes pasan por las RPC operativas existentes.

Las RPC de expedientes ejecutan sus operaciones privilegiadas en `nuvora_private`. Los datos de identificación se limitan al personal cuyo expediente puede administrar la cuenta, aunque el directorio muestre otros empleados con sucursales compartidas.

Una cuenta suspendida o eliminada lógicamente pierde acceso aunque conserve un JWT vigente. La suspensión no reasigna la administración. La recuperación de una cuenta administradora corresponde al procedimiento de infraestructura. [Administración de empresa](administracion-empresa.md)

## Archivos privados

El navegador reserva cada comprobante y luego envía los bytes a `expense-evidence`. La función comprueba el tipo, tamaño, reserva y firma del archivo antes de almacenarlo. La base comprueba nuevamente la pertenencia, los permisos y el estado del gasto cuando Storage confirma la carga. Los enlaces de los comprobantes se entregan como descarga desde la interfaz.

El servidor comprueba firmas y estructura mínima. Los PDF pueden contener contenido activo y las imágenes pueden tener datos malformados más allá de los encabezados que se comprueban. No se realiza decodificación completa, análisis antimalware ni cuarentena. Una URL firmada emitida sigue vigente hasta expirar.

Las funciones Edge aceptan los orígenes de loopback de la instalación local. Para una instalación con URL web autorizada, define `NUVORA_ALLOWED_ORIGINS` en los secretos de Edge como una lista separada por comas de orígenes completos. El control de solicitudes se aplica por cuenta y acción con una ventana de cinco minutos.

## Referencias

- [OWASP ASVS 5](https://asvs.owasp.org/) · [OWASP Top 10 2025](https://top10.owasp.org/2025/) · [OWASP API Security 2023](https://api-security.owasp.org/editions/2023/en/0x11-t10/) · [CWE-862](https://cwe.mitre.org/data/definitions/862.html)
- [Privilegios predeterminados en PostgreSQL 17](https://www.postgresql.org/docs/17/sql-alterdefaultprivileges.html) · [Seguridad de la Data API](https://supabase.com/docs/guides/api/securing-your-api) · [Configuración local de Supabase](https://supabase.com/docs/guides/local-development/cli/config)
