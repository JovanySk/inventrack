// Caché del chequeo de la base para GET /api/health.
//
// /api/health es pública y no pasa por el rate limit, así que no puede consultar la base
// en cada petición: un bucle de GET llenaría el pool de postgres.js (DB_POOL_MAX) y dejaría
// sin conexiones al resto de la app. Por eso:
//  - el resultado se reutiliza durante HEALTH_CACHE_MS (la Lambda pregunta cada 5 min y
//    el HEALTHCHECK de Docker cada 30 s, así que 10 s no oculta ninguna caída);
//  - si ya hay un chequeo en curso, las demás peticiones esperan ese mismo resultado
//    (como máximo una consulta `select 1` a la vez, aunque una se quede colgada).

export const HEALTH_CACHE_MS = 10_000;

export interface HealthChecker {
  (): Promise<boolean>;
}

export function createCachedCheck(
  check: () => Promise<boolean>,
  ttlMs: number = HEALTH_CACHE_MS,
  now: () => number = Date.now,
): HealthChecker {
  let last: { ok: boolean; at: number } | null = null;
  let inFlight: Promise<boolean> | null = null;

  return () => {
    if (last && now() - last.at < ttlMs) return Promise.resolve(last.ok);
    if (inFlight) return inFlight;

    inFlight = check()
      .catch(() => false)
      .then((ok) => {
        last = { ok, at: now() };
        return ok;
      })
      .finally(() => {
        inFlight = null;
      });
    return inFlight;
  };
}
