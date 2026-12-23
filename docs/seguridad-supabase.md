# Seguridad de PostgreSQL y Supabase

## Configuración

`supabase/config.toml` describe la instalación local. PostgreSQL 17 y la API con `public` y `graphql_public` permiten probar los contratos de Nuvora. El registro público y las sesiones anónimas están deshabilitados localmente. Auth administra las confirmaciones de correo y el segundo factor TOTP.

En el proyecto habitual, la API rechazó el esquema `nuvora_private`. El registro público y anónimo están desactivados y el acceso web ofrece inicio de sesión y recuperación. El proveedor de correo y la confirmación de correo están activos. El panel informa JWT de 3600 segundos, rotación con detección de reutilización y tolerancia de 10 segundos. El límite por IP es 150 solicitudes de contraseña/PKCE y renovación por cinco minutos, 30 de verificación y 30 de recuperación, OTP, registro o actualización por endpoint. CAPTCHA y comprobación de contraseñas filtradas están desactivados.

TOTP está habilitado, con máximo de 10 factores, y las sesiones AAL1 con factores pendientes se limitan a 15 minutos. La auditoría de Auth en la base se habilitó desde el panel; los eventos previos siguen sujetos a la retención del proveedor. El titular configura y verifica su factor en Seguridad de la cuenta. El plan gratuito limita la duración de sesiones, inactividad, sesión única, SMS MFA y comprobación de contraseñas filtradas. El cierre de sesión y la revocación de permisos desde PostgreSQL siguen disponibles.

Site URL se configuró como `http://127.0.0.1:4183`, con `http://127.0.0.1:4183/recuperar` como redirección exacta. La función de recuperación administrativa usa esa ruta por defecto; una instalación con otro dominio debe configurar `NUVORA_RECOVERY_URL` y autorizar la misma URL en Auth. Se guardó la longitud mínima de 12 caracteres y se verificó la reautenticación reciente activa. El panel enmascara el valor de longitud al consultarlo. Los enlaces OTP caducan después de 3600 segundos y se configuran con 8 dígitos. El mínimo de envío por cuenta figura en 60 segundos para SMTP propio. El correo predeterminado tiene límites de entrega y SMTP propio permanece desactivado. La política compartida aplica al cambio inicial y a la recuperación un mínimo de 12 caracteres y máximo de 72 bytes UTF-8. El cambio inicial administrativo comprueba un método de autenticación reciente de las últimas 24 horas, y Supabase Auth aplica su propia política del servidor a las solicitudes directas. El inicio de sesión mantiene compatibilidad con contraseñas existentes.

## Privilegios

Los roles web ya no reciben permisos predeterminados sobre los objetos creados por `postgres` en los esquemas de aplicación. Las migraciones futuras deben conceder explícitamente los permisos de cada tabla, rutina y secuencia. El rol administrado `supabase_admin` conserva los valores del proveedor y no es el propietario de los objetos de Nuvora.

`service_role` tiene las cuatro RPC utilizadas para inicializar la empresa o provisionar personal. Las funciones Edge usan el token de la persona para verificar acceso a las reservas de comprobantes y a las fotos. El cliente administrativo se utiliza para la operación de Auth o Storage que sigue a esa autorización. Los cargos, facturas, devoluciones y ajustes pasan por las RPC operativas existentes.

Las RPC de expedientes ejecutan sus operaciones privilegiadas en `nuvora_private`. Los datos de identificación se limitan al personal cuyo expediente puede administrar la cuenta, aunque el directorio muestre otros empleados con sucursales compartidas.

Una cuenta suspendida o eliminada lógicamente pierde acceso aunque conserve un JWT vigente. La suspensión no reasigna la administración. La recuperación de una cuenta administradora corresponde al procedimiento de infraestructura. [Administración de empresa](administracion-empresa.md)

Las mutaciones de personal (alta, asignación, estado, expediente, remuneración, fotos y recuperación administrativa), empresa y sucursales necesitan un JWT autenticado AAL2 con método TOTP. Las políticas de escritura de sucursales, asignaciones y datos de facturación comprueban esa condición aun cuando el cliente use directamente la Data API. Las RPC privilegiadas la comprueban dentro de PostgreSQL. `create-staff` comprueba `admin_mfa_verified` mediante el JWT del solicitante antes de utilizar la credencial de servicio. El cambio de contraseña inicial y la recuperación propia siguen disponibles sin factor previamente inscrito. La transferencia administrativa mantiene además su requisito de TOTP reciente de cinco minutos. Los permisos por rol y sucursal permanecen vigentes para las operaciones AAL2; el nivel de aseguramiento se deriva del JWT firmado, con su expiración normal.

Antes de aplicar esta migración a una instalación existente, comprueba que el titular y los gerentes que administran personal pueden configurar y verificar TOTP desde Empresa → Seguridad de la cuenta. Mantén la recuperación propia y el procedimiento autorizado de infraestructura disponibles.

## Archivos privados

El navegador reserva cada comprobante y luego envía los bytes a `expense-evidence`. La función comprueba el tipo, tamaño, reserva y firma del archivo antes de almacenarlo. La base comprueba nuevamente la pertenencia, los permisos y el estado del gasto cuando Storage confirma la carga. Los enlaces de los comprobantes se entregan como descarga desde la interfaz.

El servidor comprueba firmas y estructura mínima. Los PDF pueden contener contenido activo y las imágenes pueden tener datos malformados más allá de los encabezados que se comprueban. La decodificación completa, análisis antimalware y cuarentena tienen un candidato aislado en el [PR #27](https://github.com/SantiagoQuezada/Nuvora/pull/27), que permanece en borrador hasta disponer de un servidor propio. Una URL firmada emitida sigue vigente hasta expirar.

Las funciones Edge aceptan los orígenes de loopback de la instalación local. Para una instalación con URL web autorizada, define `NUVORA_ALLOWED_ORIGINS` en los secretos de Edge como una lista separada por comas de orígenes completos. El control de solicitudes se aplica por cuenta y acción con una ventana de cinco minutos.

## Referencias

- [OWASP ASVS 5](https://asvs.owasp.org/) · [OWASP Top 10 2025](https://top10.owasp.org/2025/) · [OWASP API Security 2023](https://api-security.owasp.org/editions/2023/en/0x11-t10/) · [CWE-862](https://cwe.mitre.org/data/definitions/862.html)
- [Privilegios predeterminados en PostgreSQL 17](https://www.postgresql.org/docs/17/sql-alterdefaultprivileges.html) · [Seguridad de la Data API](https://supabase.com/docs/guides/api/securing-your-api) · [Configuración local de Supabase](https://supabase.com/docs/guides/local-development/cli/config)
