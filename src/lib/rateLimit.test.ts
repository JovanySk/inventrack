import { describe, expect, it } from 'vitest';
import { createFixedWindowLimiter } from './rateLimit';

describe('createFixedWindowLimiter', () => {
  it('permite hasta el máximo y bloquea el siguiente intento', () => {
    const limiter = createFixedWindowLimiter(3, 1000);
    expect(limiter.hit('a', 0)).toBe(false);
    expect(limiter.hit('a', 1)).toBe(false);
    expect(limiter.hit('a', 2)).toBe(false);
    expect(limiter.hit('a', 3)).toBe(true);
    // Otra clave lleva su propia cuenta
    expect(limiter.hit('b', 3)).toBe(false);
  });

  it('reinicia la cuenta al terminar la ventana', () => {
    const limiter = createFixedWindowLimiter(1, 1000);
    expect(limiter.hit('a', 0)).toBe(false);
    expect(limiter.hit('a', 500)).toBe(true);
    expect(limiter.hit('a', 1000)).toBe(false);
  });
});

describe('isLimited y clear', () => {
  it('isLimited consulta sin contar un intento', () => {
    const limiter = createFixedWindowLimiter(2, 1000);
    expect(limiter.isLimited('a', 0)).toBe(false);
    limiter.hit('a', 0);
    expect(limiter.isLimited('a', 0)).toBe(false);
    limiter.hit('a', 0);
    expect(limiter.isLimited('a', 0)).toBe(true);
    expect(limiter.isLimited('a', 0)).toBe(true);
    expect(limiter.isLimited('a', 1000)).toBe(false);
  });

  it('clear olvida solo esa clave', () => {
    const limiter = createFixedWindowLimiter(1, 1000);
    limiter.hit('a', 0);
    limiter.hit('b', 0);
    limiter.clear('a');
    expect(limiter.isLimited('a', 0)).toBe(false);
    expect(limiter.isLimited('b', 0)).toBe(true);
  });
});
