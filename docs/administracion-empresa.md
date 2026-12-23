# Administración de Empresa en Nuvora

Cada base de una instalación aloja una empresa. La primera empresa empieza en DOP. Las instalaciones existentes conservan su moneda, sus identificadores y la zona operativa America/Santo_Domingo. Una sucursal puede funcionar bajo supervisión directa del administrador general.

## Inicialización

1. La persona autorizada de infraestructura comprueba que el proyecto sea el correcto y que no exista ninguna empresa.
2. En Supabase Auth, crea o identifica la cuenta nominativa que administrará la empresa y verifica que su titular haya confirmado el correo. Comprueba el UUID directamente en el proyecto.
3. Ejecuta la RPC `initialize_company(company_name, administrator)` con el rol de servicio desde una sesión administrativa del proyecto. Conserva el comprobante de autorización en el registro de cambios. Mantén la clave de servicio fuera del navegador, los repositorios y las conversaciones.
4. Comprueba una empresa, un administrador general activo y la sucursal principal. El administrador continúa en **Empresa → Sucursales** y **Usuarios**.

Una instalación existente compatible continúa con sus mismos accesos al aplicar la migración. Si hay varias empresas o más de una membresía `owner`, detén la migración. La separación o resolución de esos registros requiere una decisión del responsable y respaldos restaurados por separado.

## Transferencia ordinaria

Antes de transferir, cada titular puede configurar y verificar su autenticador en **Empresa → Seguridad de la cuenta**, incluso si todavía no existen gerentes. Escanea el QR en una aplicación TOTP propia y verifica el código. Conserva el dispositivo de autenticación bajo tu control. Al volver a iniciar sesión con un factor confirmado, Nuvora solicita el código antes de abrir el área de trabajo.

1. El administrador general abre **Empresa → Administración general**, elige a un gerente activo con correo confirmado y sucursal activa, registra el motivo y verifica un código TOTP.
2. El gerente acepta desde su sesión en Empresa con su propio TOTP. La propuesta vence a las 24 horas. El administrador puede cancelarla.
3. Completa previamente los turnos de Caja abiertos a nombre de las dos cuentas. El cambio conserva el historial de movimientos, identidades y asignaciones. El administrador anterior pasa a Operador desactivado. Las autorizaciones nuevas se comprueban contra la membresía vigente aunque la sesión anterior todavía tenga un token firmado. Una operación que ya se confirmó sigue perteneciendo a su autor original.
4. Revisa la actividad de ambos usuarios tras el cambio. La propuesta conserva el motivo, las partes, el momento de aceptación y, si se cancela, quién la canceló.

## Pérdida de acceso

- Si se perdió la contraseña, el titular usa el flujo de recuperación de Nuvora con su correo confirmado. Para transferir necesita conservar acceso a su autenticador TOTP.
- Si se perdió el correo o el segundo factor, el responsable empresarial debe contactar al operador autorizado del proyecto Supabase y acreditar la titularidad. Usa los procesos aprobados de recuperación del proveedor y registra cada intervención. La aplicación no ofrece autoasignación ni un mecanismo para eludir MFA.
- Si no se puede restablecer la cuenta mediante un procedimiento aprobado, conserva el respaldo, comprueba la restauración aislada y escala la decisión al titular y al responsable de infraestructura. No borres usuarios o membresías ni promociones usuarios mediante cambios manuales.
