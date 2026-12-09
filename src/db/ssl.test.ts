import { describe, it, expect } from 'vitest';
import { sslOption } from './ssl';

const leerCa = (path: string) => `CA de ${path}`;

describe('sslOption', () => {
  it('sin variables no usa SSL (desarrollo local)', () => {
    expect(sslOption({}, leerCa)).toBeUndefined();
    expect(sslOption({ DB_SSL: '' }, leerCa)).toBeUndefined();
    expect(sslOption({ DB_SSL: 'false' }, leerCa)).toBeUndefined();
    expect(sslOption({ DB_SSL: '0' }, leerCa)).toBeUndefined();
    expect(sslOption({ DB_SSL: 'disable' }, leerCa)).toBeUndefined();
  });

  it('require, true y 1 cifran la conexión', () => {
    expect(sslOption({ DB_SSL: 'require' }, leerCa)).toBe('require');
    expect(sslOption({ DB_SSL: ' TRUE ' }, leerCa)).toBe('require');
    expect(sslOption({ DB_SSL: '1' }, leerCa)).toBe('require');
  });

  it('DB_SSL_CA_FILE verifica el certificado y tiene prioridad sobre DB_SSL', () => {
    expect(sslOption({ DB_SSL_CA_FILE: '/certs/rds.pem', DB_SSL: 'false' }, leerCa))
      .toEqual({ ca: 'CA de /certs/rds.pem', rejectUnauthorized: true });
  });

  it('un valor no reconocido lanza error en lugar de conectar sin TLS', () => {
    expect(() => sslOption({ DB_SSL: 'verify-full' }, leerCa)).toThrow(/DB_SSL/);
    expect(() => sslOption({ DB_SSL: 'yes' }, leerCa)).toThrow(/DB_SSL/);
  });
});
