// ── Clave de firma de los JWT de sesión ──
// Falla en cerrado: en producción no hay clave por defecto. Antes se usaba
// `process.env.JWT_SECRET || 'super_secret_dev_key_only'`, y si el .env quedaba con
// JWT_SECRET vacío (p. ej. por un fallo de deploy.sh) cualquiera podía firmar un token
// de admin con la clave publicada en el repositorio.

// Clave solo para desarrollo local. Nunca se acepta en producción.
export const DEV_JWT_SECRET = 'super_secret_dev_key_only';
export const MIN_JWT_SECRET_LENGTH = 32;

export class JwtSecretError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'JwtSecretError';
  }
}

interface SecretEnv {
  JWT_SECRET?: string;
  NODE_ENV?: string;
}

// Función pura: devuelve la clave a usar o lanza JwtSecretError si en producción falta,
// es corta (< 32 caracteres) o es la clave de desarrollo.
export function resolveJwtSecret(env: SecretEnv): string {
  const secret = (env.JWT_SECRET ?? '').trim();
  if (env.NODE_ENV !== 'production') {
    return secret || DEV_JWT_SECRET;
  }
  if (!secret) {
    throw new JwtSecretError('JWT_SECRET no está definido en producción');
  }
  if (secret === DEV_JWT_SECRET) {
    throw new JwtSecretError('JWT_SECRET usa la clave de desarrollo en producción');
  }
  if (secret.length < MIN_JWT_SECRET_LENGTH) {
    throw new JwtSecretError(`JWT_SECRET debe tener al menos ${MIN_JWT_SECRET_LENGTH} caracteres en producción`);
  }
  return secret;
}

// Clave codificada para jose. Se calcula al primer uso y se reutiliza; si la
// configuración es inválida lanza en cada llamada (el middleware responde 500).
let cachedKey: Uint8Array | null = null;

export function getJwtSecretKey(): Uint8Array {
  if (cachedKey) return cachedKey;
  const secret = resolveJwtSecret({ JWT_SECRET: process.env.JWT_SECRET, NODE_ENV: process.env.NODE_ENV });
  cachedKey = new TextEncoder().encode(secret);
  return cachedKey;
}
