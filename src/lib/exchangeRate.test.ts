import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';

vi.mock('./logger', () => ({
  logger: { info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

import {
  getExchangeRates, getExchangeRateStatus, getUsdMxnRate, mxnToUsd,
  validateExchangeResponse, __resetExchangeRateCache, MAX_STALE_MS,
} from './exchangeRate';
import { logger } from './logger';

const valida = (mxn: unknown = 18.5, extra: Record<string, unknown> = {}) => ({
  result: 'success', base_code: 'USD', time_last_update_utc: 'Wed, 09 Dec 2026 00:00:01 +0000',
  rates: { USD: 1, MXN: mxn, EUR: 0.92 }, ...extra,
});

function respuesta(body: unknown, status = 200) {
  return Promise.resolve({ ok: status >= 200 && status < 300, status, json: () => Promise.resolve(body) });
}

const HORA = 1000 * 60 * 60;

describe('tipo de cambio', () => {
  let fetchMock: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    __resetExchangeRateCache();
    vi.useFakeTimers({ toFake: ['Date'] });
    vi.setSystemTime(new Date('2026-12-09T12:00:00Z'));
    fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    vi.mocked(logger.warn).mockClear();
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it('usa una respuesta válida y la guarda una hora en caché', async () => {
    fetchMock.mockImplementation(() => respuesta(valida(18.5)));
    expect(await getUsdMxnRate()).toBe(18.5);
    expect(await mxnToUsd(185)).toBe(10);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe('https://open.er-api.com/v6/latest/USD');
    expect(init.signal).toBeInstanceOf(AbortSignal);
    expect(await getExchangeRateStatus()).toEqual({ rate: 18.5, stale: false, fetchedAt: Date.now() });
  });

  it('acepta el campo base en lugar de base_code y sin campo result', async () => {
    fetchMock.mockImplementation(() => respuesta({ base: 'USD', rates: { MXN: 17.2 } }));
    expect(await getUsdMxnRate()).toBe(17.2);
  });

  it('rechaza MXN fuera de rango y sin caché devuelve null', async () => {
    fetchMock.mockImplementation(() => respuesta(valida(1850)));
    expect(await getUsdMxnRate()).toBeNull();
    expect(logger.warn).toHaveBeenCalled();
    expect(await getExchangeRateStatus()).toEqual({ rate: null, stale: false, fetchedAt: null });
  });

  it('rechaza una moneda base incorrecta', async () => {
    fetchMock.mockImplementation(() => respuesta(valida(18.5, { base_code: 'EUR' })));
    expect(await getExchangeRates()).toBeNull();
  });

  it('rechaza result distinto de success', async () => {
    fetchMock.mockImplementation(() => respuesta(valida(18.5, { result: 'error' })));
    expect(await getUsdMxnRate()).toBeNull();
  });

  it('error de red con caché previa: devuelve la última tasa marcada como desactualizada', async () => {
    fetchMock.mockImplementationOnce(() => respuesta(valida(18.5)));
    expect(await getUsdMxnRate()).toBe(18.5);
    const primera = Date.now();

    vi.setSystemTime(Date.now() + HORA + 1000); // caché expirada
    fetchMock.mockImplementation(() => Promise.reject(new TypeError('fetch failed')));
    expect(await getUsdMxnRate()).toBe(18.5);
    expect(await getExchangeRateStatus()).toEqual({ rate: 18.5, stale: true, fetchedAt: primera });
    expect(logger.warn).toHaveBeenCalled();

    // Al volver el servicio se limpia la marca
    fetchMock.mockImplementation(() => respuesta(valida(19.1)));
    expect(await getExchangeRateStatus()).toEqual({ rate: 19.1, stale: false, fetchedAt: Date.now() });
  });

  it('respuesta inválida con caché previa también usa la última tasa válida', async () => {
    fetchMock.mockImplementationOnce(() => respuesta(valida(18.5)));
    await getUsdMxnRate();
    vi.setSystemTime(Date.now() + HORA + 1000);
    fetchMock.mockImplementation(() => respuesta(valida(0.5)));
    expect((await getExchangeRateStatus()).stale).toBe(true);
    expect(await getUsdMxnRate()).toBe(18.5);
  });

  it('una tasa más vieja que MAX_STALE_MS ya no se usa', async () => {
    fetchMock.mockImplementationOnce(() => respuesta(valida(18.5)));
    expect(await getUsdMxnRate()).toBe(18.5);
    const primera = Date.now();
    fetchMock.mockImplementation(() => Promise.reject(new TypeError('fetch failed')));

    vi.setSystemTime(primera + MAX_STALE_MS);
    expect(await getUsdMxnRate()).toBe(18.5);

    vi.setSystemTime(primera + MAX_STALE_MS + 1);
    expect(await getUsdMxnRate()).toBeNull();
    expect(await getExchangeRateStatus()).toEqual({ rate: null, stale: false, fetchedAt: null });

    // Si el servicio vuelve, se usa la nueva tasa
    fetchMock.mockImplementation(() => respuesta(valida(19.1)));
    expect(await getExchangeRateStatus()).toEqual({ rate: 19.1, stale: false, fetchedAt: Date.now() });
  });

  it('error de red sin caché devuelve null', async () => {
    fetchMock.mockImplementation(() => Promise.reject(new TypeError('fetch failed')));
    expect(await getUsdMxnRate()).toBeNull();
    expect(await mxnToUsd(100)).toBeNull();
  });

  it('HTTP 500 sin caché devuelve null', async () => {
    fetchMock.mockImplementation(() => respuesta({}, 500));
    expect(await getUsdMxnRate()).toBeNull();
  });
});

describe('validateExchangeResponse', () => {
  it('detecta cada caso inválido', () => {
    expect(validateExchangeResponse(null).ok).toBe(false);
    expect(validateExchangeResponse({ base_code: 'USD', rates: [] }).ok).toBe(false);
    expect(validateExchangeResponse({ base_code: 'USD', rates: { MXN: '18.5' } }).ok).toBe(false);
    expect(validateExchangeResponse({ base_code: 'USD', rates: { MXN: Infinity } }).ok).toBe(false);
    expect(validateExchangeResponse({ base_code: 'USD', rates: { MXN: 4.99 } }).ok).toBe(false);
    expect(validateExchangeResponse({ base_code: 'USD', rates: { MXN: 50 } }).ok).toBe(true);
    expect(validateExchangeResponse({ base_code: 'USD', rates: { MXN: 5 } }).ok).toBe(true);
  });
});
