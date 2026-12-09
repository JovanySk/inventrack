import { describe, it, expect } from 'vitest';
import { resolveJwtSecret, DEV_JWT_SECRET, JwtSecretError } from './jwtSecret';

const LARGA = 'x'.repeat(48);

describe('resolveJwtSecret', () => {
  it('en desarrollo usa la clave de desarrollo si falta', () => {
    expect(resolveJwtSecret({ NODE_ENV: 'development' })).toBe(DEV_JWT_SECRET);
    expect(resolveJwtSecret({})).toBe(DEV_JWT_SECRET);
    expect(resolveJwtSecret({ JWT_SECRET: '' })).toBe(DEV_JWT_SECRET);
  });

  it('en desarrollo respeta la clave definida', () => {
    expect(resolveJwtSecret({ JWT_SECRET: 'corta', NODE_ENV: 'test' })).toBe('corta');
  });

  it('en producción rechaza la clave vacía o ausente', () => {
    expect(() => resolveJwtSecret({ NODE_ENV: 'production' })).toThrow(JwtSecretError);
    expect(() => resolveJwtSecret({ JWT_SECRET: '', NODE_ENV: 'production' })).toThrow(JwtSecretError);
    expect(() => resolveJwtSecret({ JWT_SECRET: '   ', NODE_ENV: 'production' })).toThrow(JwtSecretError);
  });

  it('en producción rechaza la clave de desarrollo publicada', () => {
    expect(() => resolveJwtSecret({ JWT_SECRET: DEV_JWT_SECRET, NODE_ENV: 'production' })).toThrow(/desarrollo/);
  });

  it('en producción rechaza claves de menos de 32 caracteres', () => {
    expect(() => resolveJwtSecret({ JWT_SECRET: 'x'.repeat(31), NODE_ENV: 'production' })).toThrow(/32/);
    expect(resolveJwtSecret({ JWT_SECRET: 'x'.repeat(32), NODE_ENV: 'production' })).toBe('x'.repeat(32));
  });

  it('en producción acepta una clave larga', () => {
    expect(resolveJwtSecret({ JWT_SECRET: LARGA, NODE_ENV: 'production' })).toBe(LARGA);
  });
});
