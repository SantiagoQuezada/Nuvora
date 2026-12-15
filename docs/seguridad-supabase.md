# Seguridad de PostgreSQL y Supabase

## Configuración

`supabase/config.toml` describe la instalación local. PostgreSQL 17 y la API con `public` y `graphql_public` permiten probar los contratos de Nuvora. El registro público y las sesiones anónimas están deshabilitados localmente. Auth administra las confirmaciones de correo y el segundo factor TOTP.

En el proyecto habitual, la API rechazó el esquema `nuvora_private`. Auth confirmó que la confirmación de correo está habilitada y que el registro público está abierto. El asesor reportó la protección contra contraseñas comprometidas desactivada. Cambiar la configuración alojada requiere una decisión explícita. La API pública no informa la política completa de contraseñas, sesiones ni redirecciones.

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
