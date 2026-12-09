import { logger } from './logger';

// ── Utilidades HTTP comunes para las rutas de API y el middleware ──

const JSON_HEADERS = { 'Content-Type': 'application/json' };

// Respuesta JSON genérica
export function jsonResponse(body: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...JSON_HEADERS, ...headers },
  });
}

// Error de validación / negocio (400, 401, 403, 404, 409...) con mensaje para el cliente
export function jsonError(message: string, status: number, extra: Record<string, unknown> = {}): Response {
  return jsonResponse({ error: message, ...extra }, status);
}

// Contexto mínimo que necesita serverError (compatible con el APIContext de Astro)
export interface ErrorContext {
  locals?: { requestId?: string };
  url?: URL;
  request?: Request;
}

export const INTERNAL_ERROR_MESSAGE = 'Error interno del servidor';

// Error 500: registra el error completo en el log y al cliente solo le devuelve
// un mensaje genérico con el requestId para poder rastrearlo en CloudWatch.
export function serverError(err: unknown, ctx: ErrorContext, message = 'Error no controlado en la API'): Response {
  const requestId = ctx.locals?.requestId;
  const path = ctx.url?.pathname;
  const method = ctx.request?.method;

  logger.error({ err, requestId, path, method }, message);

  return jsonResponse({ error: INTERNAL_ERROR_MESSAGE, requestId: requestId ?? null }, 500);
}

// ── Request ID ──
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function isUuid(value: string | null | undefined): value is string {
  return typeof value === 'string' && UUID_RE.test(value);
}

// Reutiliza el X-Request-Id entrante solo si es un UUID válido; si no, genera uno nuevo.
export function resolveRequestId(incoming: string | null | undefined, generate: () => string = () => crypto.randomUUID()): string {
  const trimmed = incoming?.trim();
  return isUuid(trimmed) ? trimmed.toLowerCase() : generate();
}

// ── IP real del cliente ──
// Detrás de Caddy todas las peticiones llegan desde la IP del proxy. Si TRUST_PROXY=true
// se toma el primer valor de X-Forwarded-For (el cliente original). Solo debe activarse
// cuando el contenedor NO está expuesto directamente, porque esa cabecera se puede falsificar.
const MAX_IP_LENGTH = 64;

export function getClientIp(
  forwardedFor: string | null | undefined,
  directAddress: string | null | undefined,
  trustProxy: boolean,
): string {
  if (trustProxy && forwardedFor) {
    const first = forwardedFor.split(',')[0]?.trim();
    if (first && first.length <= MAX_IP_LENGTH) return first;
  }
  const direct = directAddress?.trim();
  return direct || '127.0.0.1';
}

export function isTrustProxyEnabled(value: string | undefined = process.env.TRUST_PROXY): boolean {
  return (value ?? '').trim().toLowerCase() === 'true';
}

// ── Violación de unicidad de PostgreSQL (código 23505) ──
// postgres.js pone code y constraint_name en el error; algunas versiones de drizzle lo
// envuelven y el error original queda en `cause`. Devuelve el nombre de la restricción
// (o '' si no viene) cuando es una violación de unicidad, y null en cualquier otro caso.
export function uniqueViolation(err: unknown): string | null {
  for (let e: any = err, depth = 0; e && typeof e === 'object' && depth < 3; e = e.cause, depth++) {
    if (e.code === '23505') return typeof e.constraint_name === 'string' ? e.constraint_name : '';
  }
  return null;
}

// true si el error es un SKU repetido en productos (codigo_sku UNIQUE)
export function isDuplicateSku(err: unknown): boolean {
  const constraint = uniqueViolation(err);
  return constraint !== null && (constraint === '' || constraint.toLowerCase().includes('sku'));
}
