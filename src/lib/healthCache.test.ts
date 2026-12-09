import { describe, it, expect, vi } from 'vitest';
import { createCachedCheck } from './healthCache';

describe('createCachedCheck', () => {
  it('reutiliza el resultado mientras no venza la caché', async () => {
    let t = 0;
    const check = vi.fn().mockResolvedValue(true);
    const cached = createCachedCheck(check, 10_000, () => t);

    expect(await cached()).toBe(true);
    t = 9_999;
    expect(await cached()).toBe(true);
    expect(check).toHaveBeenCalledTimes(1);

    t = 10_000;
    check.mockResolvedValueOnce(false);
    expect(await cached()).toBe(false);
    expect(check).toHaveBeenCalledTimes(2);
  });

  it('las peticiones simultáneas comparten una sola consulta', async () => {
    let resolver: (ok: boolean) => void = () => {};
    const check = vi.fn(() => new Promise<boolean>((r) => { resolver = r; }));
    const cached = createCachedCheck(check, 10_000, () => 0);

    const respuestas = Array.from({ length: 50 }, () => cached());
    expect(check).toHaveBeenCalledTimes(1);
    resolver(true);
    expect(await Promise.all(respuestas)).toEqual(Array(50).fill(true));
  });

  it('un error del chequeo cuenta como base caída y también se guarda', async () => {
    const check = vi.fn().mockRejectedValue(new Error('sin conexión'));
    const cached = createCachedCheck(check, 10_000, () => 0);
    expect(await cached()).toBe(false);
    expect(await cached()).toBe(false);
    expect(check).toHaveBeenCalledTimes(1);
  });
});
