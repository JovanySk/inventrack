import { defineMiddleware } from 'astro:middleware';
import type { APIContext, MiddlewareNext } from 'astro';
import { logger } from '@/lib/logger';
import { jwtVerify } from 'jose';
import { getClientIp, isTrustProxyEnabled, jsonError, resolveRequestId, serverError } from '@/lib/http';
import { canAccessPage, isAllowed, isStaticAssetPath, matchesPrefix, requiredPermission } from '@/lib/permissions';
import { getJwtSecretKey } from '@/lib/jwtSecret';

// Rutas de página que NO requieren autenticación
const PUBLIC_PAGES = ['/login', '/confirm'];

// Rutas de API que NO requieren autenticación
// /api/health la consulta la Lambda de monitoreo: es pública y no cuenta para el rate limit.
const HEALTH_PATH = '/api/health';
const PUBLIC_API = ['/api/forgot-password', '/api/auth/register', '/api/auth/confirm', HEALTH_PATH];

// Detrás de Caddy (TRUST_PROXY=true) la IP real viene en X-Forwarded-For
const TRUST_PROXY = isTrustProxyEnabled();

// ── Rate Limiter en Memoria ──
const rateLimitCache = new Map<string, { count: number, resetTime: number }>();
const RATE_LIMIT_WINDOW_MS = 15 * 60 * 1000;
// En desarrollo Vite sirve cada módulo como petición aparte: se usa un límite mayor.
const MAX_REQUESTS = import.meta.env.DEV ? 5000 : 150;

function isRateLimited(ip: string): boolean {
  const now = Date.now();
  const record = rateLimitCache.get(ip);

  if (rateLimitCache.size > 10000) rateLimitCache.clear();

  if (!record || record.resetTime < now) {
    rateLimitCache.set(ip, { count: 1, resetTime: now + RATE_LIMIT_WINDOW_MS });
    return false;
  }
  if (record.count >= MAX_REQUESTS) {
    return true;
  }
  record.count++;
  return false;
}

// Agrega una cabecera aunque la respuesta tenga cabeceras inmutables
function withHeader(response: Response, name: string, value: string): Response {
  try {
    response.headers.set(name, value);
    return response;
  } catch {
    const copy = new Response(response.body, response);
    copy.headers.set(name, value);
    return copy;
  }
}

export const onRequest = defineMiddleware(async (context, next) => {
  const { pathname } = context.url;

  // Assets estáticos: nunca rutas de /api/ (ver isStaticAssetPath)
  if (isStaticAssetPath(pathname)) {
    return next();
  }

  // ── Request ID ──
  const requestId = resolveRequestId(context.request.headers.get('x-request-id'));
  context.locals.requestId = requestId;

  // ── IP real del cliente ──
  let directAddress: string | undefined;
  try {
    directAddress = context.clientAddress;
  } catch {
    directAddress = undefined;
  }
  const ip = getClientIp(context.request.headers.get('x-forwarded-for'), directAddress, TRUST_PROXY);
  context.locals.clientIp = ip;

  const isApi = matchesPrefix(pathname, '/api');
  const start = performance.now();

  let response: Response;
  try {
    response = await handleRequest(context, next, ip);
  } catch (err) {
    // Las páginas siguen usando el manejo de errores de Astro
    if (!isApi) throw err;
    response = serverError(err, context, 'Error no controlado en la API');
  }

  response = withHeader(response, 'X-Request-Id', requestId);

  // ── Log de acceso estructurado (sin cookies, tokens ni cuerpos) ──
  if (isApi) {
    logger.info({
      method: context.request.method,
      path: pathname,
      status: response.status,
      ms: Math.round(performance.now() - start),
      requestId,
      ip,
    }, 'Petición de API');
  }

  return response;
});

// Lógica original: rate limit, autenticación JWT, autorización y cabeceras de seguridad
async function handleRequest(context: APIContext, next: MiddlewareNext, ip: string): Promise<Response> {
  const { pathname } = context.url;

  // Health check: sin rate limit ni autenticación. No satura la base porque el endpoint
  // cachea el `select 1` unos segundos y comparte la consulta en curso (src/lib/healthCache.ts).
  if (pathname === HEALTH_PATH) {
    return next();
  }

  // Rate Limit
  if (isRateLimited(ip)) {
    logger.warn(`Rate limit excedido por IP: ${ip} en la ruta ${pathname}`);
    if (matchesPrefix(pathname, '/api')) {
      return new Response(JSON.stringify({ error: 'Demasiadas peticiones. Intente más tarde.' }), {
        status: 429, headers: { 'Content-Type': 'application/json', 'Retry-After': '900' }
      });
    }
    return new Response('429 Too Many Requests', { status: 429 });
  }

  // Páginas públicas
  if (PUBLIC_PAGES.includes(pathname)) {
    return next();
  }

  // APIs públicas
  if (PUBLIC_API.includes(pathname)) {
    return next();
  }

  // Clave del JWT: en producción no hay clave por defecto (src/lib/jwtSecret.ts).
  // Si falta o es débil se responde 500 en vez de aceptar tokens firmados con una clave pública.
  let jwtKey: Uint8Array;
  try {
    jwtKey = getJwtSecretKey();
  } catch (err) {
    logger.error({ err: (err as Error).message }, 'Configuración inválida de JWT_SECRET');
    if (matchesPrefix(pathname, '/api')) {
      return jsonError('Error de configuración del servidor', 500);
    }
    return new Response('500 Error de configuración del servidor', { status: 500 });
  }

  // Verificar sesión JWT
  const token = context.cookies.get('inventrack-token')?.value;
  let payload = null;

  if (token) {
    try {
      const { payload: jwtPayload } = await jwtVerify(token, jwtKey);
      payload = jwtPayload;
    } catch (err) {
      logger.warn(`JWT inválido o expirado de la IP: ${ip}`);
    }
  }

  if (!payload) {
    if (matchesPrefix(pathname, '/api')) {
      return new Response(JSON.stringify({ error: 'No autenticado. Token inválido o expirado.' }), {
        status: 401,
        headers: { 'Content-Type': 'application/json' },
      });
    }
    return context.redirect('/login');
  }

  const role = (payload.role as string) || 'demo';
  const permissions = (payload.permissions as string[]) || [];

  context.locals.userId = payload.id as number;
  context.locals.userRole = role;
  context.locals.userName = payload.name as string;
  context.locals.permissions = permissions;

  // ── Autorización ──
  // Páginas con permiso propio (tabla PAGE_PERMISSIONS, comparada por segmentos y decodificada)
  if (!matchesPrefix(pathname, '/api') && !canAccessPage(pathname, permissions)) {
    return context.redirect('/');
  }

  // API: tabla explícita (prefijo, método) -> permiso en src/lib/permissions.ts.
  // Los métodos que escriben sobre rutas que no están en la tabla se deniegan por defecto.
  if (matchesPrefix(pathname, '/api')) {
    const rule = requiredPermission(context.request.method, pathname);
    if (!isAllowed(rule, permissions)) {
      logger.warn({ method: context.request.method, path: pathname, role, rule }, 'Acceso denegado a la API');
      return jsonError('Acceso denegado: permisos insuficientes', 403);
    }
  }

  const response = await next();

  // ── Security Headers ──
  response.headers.set('X-Content-Type-Options', 'nosniff');
  response.headers.set('X-Frame-Options', 'DENY');
  response.headers.set('X-XSS-Protection', '1; mode=block');
  response.headers.set('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
  response.headers.set('Content-Security-Policy', "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:;");

  return response;
}