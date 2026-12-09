// Integración con open.er-api.com — gratuita, sin API key
// Convierte precios de MXN a USD en tiempo real
//
// La respuesta se valida ANTES de usarla (resultado, moneda base y rango de MXN).
// Si el servicio falla o responde algo raro se conserva la última tasa válida,
// aunque haya pasado la hora de caché, y se marca como desactualizada (stale).
// Esa tasa vieja solo se usa hasta MAX_STALE_MS (48 h); después se devuelve null y
// el dashboard deja de mostrar la conversión en lugar de enseñar un dato de hace días.

import { logger } from './logger';

interface ExchangeRates {
  base:  string;
  rates: Record<string, number>;
  time_last_update_utc: string;
}

export interface ExchangeRateStatus {
  rate:      number | null;  // MXN por 1 USD
  stale:     boolean;        // true si la tasa no viene de la consulta más reciente
  fetchedAt: number | null;  // epoch ms en que se obtuvo la tasa válida
}

const API_URL     = 'https://open.er-api.com/v6/latest/USD';
const CACHE_TTL   = 1000 * 60 * 60; // 1 hora
export const MAX_STALE_MS = 1000 * 60 * 60 * 48; // antigüedad máxima de una tasa desactualizada
const TIMEOUT_MS  = 5000;
const MXN_MIN     = 5;
const MXN_MAX     = 50;

let cache: { data: ExchangeRates; fetchedAt: number } | null = null;
let stale = false;

/** Valida la respuesta del servicio; devuelve los datos normalizados o el motivo del rechazo. */
export function validateExchangeResponse(json: unknown): { ok: true; data: ExchangeRates } | { ok: false; reason: string } {
  if (!json || typeof json !== 'object') return { ok: false, reason: 'respuesta no es un objeto' };
  const r = json as Record<string, unknown>;

  if ('result' in r && r.result !== 'success') return { ok: false, reason: `result=${String(r.result)}` };

  const base = r.base_code ?? r.base;
  if (base !== 'USD') return { ok: false, reason: `moneda base inesperada: ${String(base)}` };

  const rates = r.rates;
  if (!rates || typeof rates !== 'object' || Array.isArray(rates)) return { ok: false, reason: 'rates no es un objeto' };

  const mxn = (rates as Record<string, unknown>).MXN;
  if (typeof mxn !== 'number' || !Number.isFinite(mxn)) return { ok: false, reason: 'rates.MXN no es un número' };
  if (mxn < MXN_MIN || mxn > MXN_MAX) return { ok: false, reason: `rates.MXN fuera de rango: ${mxn}` };

  return {
    ok: true,
    data: {
      base: 'USD',
      rates: rates as Record<string, number>,
      time_last_update_utc: typeof r.time_last_update_utc === 'string' ? r.time_last_update_utc : '',
    },
  };
}

export async function getExchangeRates(): Promise<ExchangeRates | null> {
  // Retornar caché si es válida
  if (cache && Date.now() - cache.fetchedAt < CACHE_TTL) {
    return cache.data;
  }

  try {
    const res = await fetch(API_URL, { signal: AbortSignal.timeout(TIMEOUT_MS) });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);

    const check = validateExchangeResponse(await res.json());
    if (!check.ok) throw new Error(`respuesta inválida (${check.reason})`);

    cache = { data: check.data, fetchedAt: Date.now() };
    stale = false;
    return check.data;
  } catch (err: any) {
    const motivo = err?.name === 'TimeoutError' ? `sin respuesta en ${TIMEOUT_MS / 1000} s` : (err?.message ?? String(err));
    if (cache && Date.now() - cache.fetchedAt <= MAX_STALE_MS) {
      stale = true;
      logger.warn({ motivo, fetchedAt: new Date(cache.fetchedAt).toISOString() },
        '[ExchangeRate] No se pudo actualizar el tipo de cambio; se usa la última tasa válida');
      return cache.data;
    }
    if (cache) {
      logger.warn({ motivo, fetchedAt: new Date(cache.fetchedAt).toISOString() },
        '[ExchangeRate] No se pudo actualizar el tipo de cambio y la última tasa válida es demasiado vieja');
      return null;
    }
    logger.warn({ motivo }, '[ExchangeRate] No se pudo obtener el tipo de cambio y no hay tasa previa');
    return null;
  }
}

/** Tasa actual con su estado: stale=true si es la última válida pero no se pudo refrescar. */
export async function getExchangeRateStatus(): Promise<ExchangeRateStatus> {
  const rates = await getExchangeRates();
  return {
    rate:      rates?.rates?.MXN ?? null,
    stale:     rates ? stale : false,
    fetchedAt: rates && cache ? cache.fetchedAt : null,
  };
}

export async function mxnToUsd(mxnAmount: number): Promise<number | null> {
  const rates = await getExchangeRates();
  if (!rates?.rates?.MXN) return null;

  const usd = mxnAmount / rates.rates.MXN;
  return Math.round(usd * 100) / 100;
}

export async function getUsdMxnRate(): Promise<number | null> {
  const rates = await getExchangeRates();
  return rates?.rates?.MXN ?? null;
}

/** Solo para pruebas: limpia la caché del módulo. */
export function __resetExchangeRateCache(): void {
  cache = null;
  stale = false;
}
