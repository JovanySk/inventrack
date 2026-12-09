// ── Freno de intentos fallidos de login ──
// El bloqueo va por IP y por la pareja IP+correo, nunca solo por cuenta: antes 5 contraseñas
// incorrectas desde cualquier lugar bloqueaban la cuenta 15 minutos para todos, así que un
// visitante podía dejar inutilizable la cuenta demo pública (o la de un admin) con un bucle.
// Ahora quien falla solo se bloquea a sí mismo. Es en memoria y por proceso, como rateLimit.ts.
import { createFixedWindowLimiter } from './rateLimit';

export const LOGIN_WINDOW_MS = 15 * 60 * 1000;
// Fallos permitidos para un mismo correo desde una misma IP
export const MAX_FAILS_PER_PAIR = 5;
// Fallos permitidos desde una IP sumando todos los correos (frena el rociado de contraseñas)
export const MAX_FAILS_PER_IP = 20;

export type LoginGate = 'ok' | 'locked' | 'too-many';

export function createLoginThrottle(
  maxPerPair = MAX_FAILS_PER_PAIR,
  maxPerIp = MAX_FAILS_PER_IP,
  windowMs = LOGIN_WINDOW_MS,
) {
  const byPair = createFixedWindowLimiter(maxPerPair, windowMs);
  const byIp = createFixedWindowLimiter(maxPerIp, windowMs);
  const pairKey = (ip: string, email: string) => `${ip}|${email.trim().toLowerCase()}`;

  return {
    /** Consulta antes de verificar la contraseña; no cuenta como intento */
    check(ip: string, email: string, now = Date.now()): LoginGate {
      if (byIp.isLimited(ip, now)) return 'too-many';
      if (byPair.isLimited(pairKey(ip, email), now)) return 'locked';
      return 'ok';
    },
    /** Registra un fallo (correo inexistente o contraseña incorrecta) */
    fail(ip: string, email: string, now = Date.now()): void {
      byIp.hit(ip, now);
      byPair.hit(pairKey(ip, email), now);
    },
    /** Login correcto: olvida los fallos de esa pareja (los de la IP siguen contando) */
    succeed(ip: string, email: string): void {
      byPair.clear(pairKey(ip, email));
    },
    reset(): void {
      byPair.reset();
      byIp.reset();
    },
  };
}

// Instancia única por proceso, compartida por todas las peticiones a /login
export const loginThrottle = createLoginThrottle();

// Hash bcrypt (costo 10, como los de db/init.sql) de una contraseña aleatoria que nadie conoce: login.astro
// compara contra él cuando el correo no existe, para que el tiempo no delate la cuenta.
export const DUMMY_HASH = '$2a$10$N7vXbm1NWVvNfSXDFz5vuOmMxJob/xl5a4lRaS9e.SgGDxH2IzFCy';
