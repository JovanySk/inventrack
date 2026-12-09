import { describe, it, expect, vi, beforeEach } from 'vitest';

// El logger real usa pino-pretty en modo DEV; en las pruebas solo se espía
vi.mock('./logger', () => ({
  logger: { error: vi.fn(), info: vi.fn(), warn: vi.fn() },
}));

import { logger } from './logger';
import {
  jsonResponse,
  jsonError,
  serverError,
  INTERNAL_ERROR_MESSAGE,
  isUuid,
  resolveRequestId,
  getClientIp,
  isTrustProxyEnabled,
  uniqueViolation,
  isDuplicateSku,
} from './http';

const RID = '3f2b8c1e-9d4a-4b7e-8a21-5c6d7e8f9a0b';

describe('http helpers', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  describe('jsonResponse / jsonError', () => {
    it('jsonResponse serializa y pone Content-Type JSON', async () => {
      const res = jsonResponse({ ok: true }, 201);
      expect(res.status).toBe(201);
      expect(res.headers.get('Content-Type')).toBe('application/json');
      expect(await res.json()).toEqual({ ok: true });
    });

    it('jsonError conserva el mensaje y el status de validación', async () => {
      const res = jsonError('ID inválido', 400);
      expect(res.status).toBe(400);
      expect(await res.json()).toEqual({ error: 'ID inválido' });
    });
  });

  describe('serverError', () => {
    it('no expone el mensaje interno y devuelve el requestId', async () => {
      const err = new Error('password authentication failed for user "admin"');
      const res = serverError(err, {
        locals: { requestId: RID },
        url: new URL('http://localhost/api/products?search=x'),
        request: new Request('http://localhost/api/products', { method: 'POST' }),
      }, 'Error creando producto');

      expect(res.status).toBe(500);
      expect(res.headers.get('Content-Type')).toBe('application/json');
      const body = await res.json();
      expect(body).toEqual({ error: INTERNAL_ERROR_MESSAGE, requestId: RID });
      expect(JSON.stringify(body)).not.toContain('password');
    });

    it('registra el error completo con requestId, path y método', () => {
      const err = new Error('boom');
      serverError(err, {
        locals: { requestId: RID },
        url: new URL('http://localhost/api/dashboard'),
        request: new Request('http://localhost/api/dashboard'),
      }, 'Error generando el dashboard');

      expect(logger.error).toHaveBeenCalledWith(
        { err, requestId: RID, path: '/api/dashboard', method: 'GET' },
        'Error generando el dashboard',
      );
    });

    it('funciona sin contexto completo (requestId null)', async () => {
      const res = serverError('fallo raro', {});
      expect(await res.json()).toEqual({ error: INTERNAL_ERROR_MESSAGE, requestId: null });
    });
  });

  describe('request id', () => {
    it('isUuid acepta UUID válidos y rechaza otros valores', () => {
      expect(isUuid(RID)).toBe(true);
      expect(isUuid('no-es-uuid')).toBe(false);
      expect(isUuid(`${RID}\nX-Inyeccion: 1`)).toBe(false);
      expect(isUuid(null)).toBe(false);
    });

    it('reutiliza un X-Request-Id entrante válido', () => {
      expect(resolveRequestId(` ${RID.toUpperCase()} `)).toBe(RID);
    });

    it('genera uno nuevo si el entrante no es válido o no existe', () => {
      const gen = () => 'nuevo-id';
      expect(resolveRequestId('abc', gen)).toBe('nuevo-id');
      expect(resolveRequestId(null, gen)).toBe('nuevo-id');
      expect(isUuid(resolveRequestId(undefined))).toBe(true);
    });
  });
});

describe('getClientIp', () => {
  it('sin TRUST_PROXY usa la dirección directa e ignora X-Forwarded-For', () => {
    expect(getClientIp('1.2.3.4', '172.18.0.5', false)).toBe('172.18.0.5');
  });

  it('con TRUST_PROXY toma el primer valor de X-Forwarded-For recortado', () => {
    expect(getClientIp(' 203.0.113.7 , 10.0.0.1', '172.18.0.5', true)).toBe('203.0.113.7');
    expect(getClientIp('2001:db8::1', '172.18.0.5', true)).toBe('2001:db8::1');
  });

  it('con TRUST_PROXY pero sin cabecera usa la dirección directa', () => {
    expect(getClientIp(null, '172.18.0.5', true)).toBe('172.18.0.5');
    expect(getClientIp('', '172.18.0.5', true)).toBe('172.18.0.5');
    expect(getClientIp(' , 10.0.0.1', '172.18.0.5', true)).toBe('172.18.0.5');
  });

  it('descarta valores absurdamente largos', () => {
    expect(getClientIp('x'.repeat(200), '172.18.0.5', true)).toBe('172.18.0.5');
  });

  it('usa 127.0.0.1 si no hay ninguna dirección', () => {
    expect(getClientIp(null, undefined, false)).toBe('127.0.0.1');
  });

  it('isTrustProxyEnabled solo acepta "true"', () => {
    expect(isTrustProxyEnabled('true')).toBe(true);
    expect(isTrustProxyEnabled(' TRUE ')).toBe(true);
    expect(isTrustProxyEnabled('1')).toBe(false);
    expect(isTrustProxyEnabled('')).toBe(false);
  });
});

describe('violación de unicidad', () => {
  const pgError = (code: string, constraint_name?: string) => Object.assign(new Error('duplicate key'), { code, constraint_name });

  it('detecta el código 23505 directo o dentro de cause', () => {
    expect(uniqueViolation(pgError('23505', 'productos_codigo_sku_key'))).toBe('productos_codigo_sku_key');
    expect(uniqueViolation(new Error('envuelto', { cause: pgError('23505', 'x_key') }))).toBe('x_key');
    expect(uniqueViolation(pgError('23505'))).toBe('');
  });

  it('ignora otros errores', () => {
    expect(uniqueViolation(pgError('23503', 'fk'))).toBeNull();
    expect(uniqueViolation(new Error('otra cosa'))).toBeNull();
    expect(uniqueViolation(null)).toBeNull();
    expect(uniqueViolation('texto')).toBeNull();
  });

  it('isDuplicateSku solo para la restricción del SKU', () => {
    expect(isDuplicateSku(pgError('23505', 'productos_codigo_sku_key'))).toBe(true);
    expect(isDuplicateSku(pgError('23505'))).toBe(true);
    expect(isDuplicateSku(pgError('23505', 'categorias_nombre_key'))).toBe(false);
    expect(isDuplicateSku(new Error('fallo de red'))).toBe(false);
  });
});
