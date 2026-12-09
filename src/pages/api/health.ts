import type { APIRoute } from 'astro';
import { sql } from 'drizzle-orm';
import { logger } from '@/lib/logger';
import { createCachedCheck } from '@/lib/healthCache';

// GET /api/health → lo consulta la Lambda de monitoreo cada 5 minutos y el HEALTHCHECK de Docker.
// Público (sin JWT) y fuera del rate limit; ver src/middleware.ts. Para que no se pueda usar
// para saturar el pool, el `select 1` se cachea unos segundos (ver src/lib/healthCache.ts).
// La respuesta solo trae status y db: la versión desplegada (campo `version` de cada log)
// y el uptime van a los logs, no a un endpoint público.
const DB_TIMEOUT_MS = 2000;

async function checkDb(): Promise<boolean> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    // Import dinámico: si falta DATABASE_URL el error se queda aquí y el endpoint responde 503
    const { db } = await import('@/db');
    const timeout = new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error(`select 1 tardó más de ${DB_TIMEOUT_MS} ms`)), DB_TIMEOUT_MS);
    });
    await Promise.race([db.execute(sql`select 1`), timeout]);
    return true;
  } catch (err) {
    logger.error({
      err,
      path: '/api/health',
      uptimeSeconds: Math.floor(process.uptime()),
    }, 'Health check: la base de datos no responde');
    return false;
  } finally {
    if (timer) clearTimeout(timer);
  }
}

const cachedCheckDb = createCachedCheck(checkDb);

export const GET: APIRoute = async ({ locals }) => {
  const dbOk = await cachedCheckDb();

  const body = {
    status: dbOk ? 'ok' : 'degraded',
    db: dbOk ? 'ok' : 'error',
    requestId: locals.requestId,
  };

  return new Response(JSON.stringify(body), {
    status: dbOk ? 200 : 503,
    headers: {
      'Content-Type': 'application/json',
      'Cache-Control': 'no-store',
    },
  });
};
