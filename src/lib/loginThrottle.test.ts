import { describe, expect, it } from 'vitest';
import { createLoginThrottle } from './loginThrottle';

describe('createLoginThrottle', () => {
  it('bloquea la pareja IP+correo tras 5 fallos, no la cuenta para otras IP', () => {
    const t = createLoginThrottle(5, 20, 1000);
    for (let i = 0; i < 5; i++) {
      expect(t.check('1.1.1.1', 'demo@inventrack.com', 0)).toBe('ok');
      t.fail('1.1.1.1', 'demo@inventrack.com', 0);
    }
    expect(t.check('1.1.1.1', 'demo@inventrack.com', 0)).toBe('locked');
    // Mayúsculas o espacios no esquivan el bloqueo
    expect(t.check('1.1.1.1', ' DEMO@inventrack.com', 0)).toBe('locked');
    // La cuenta demo sigue disponible para cualquier otro visitante
    expect(t.check('2.2.2.2', 'demo@inventrack.com', 0)).toBe('ok');
    // El atacante puede seguir con otro correo hasta el tope por IP
    expect(t.check('1.1.1.1', 'admin@inventrack.com', 0)).toBe('ok');
  });

  it('limita los fallos por IP sumando todos los correos', () => {
    const t = createLoginThrottle(5, 3, 1000);
    t.fail('1.1.1.1', 'a@x.com', 0);
    t.fail('1.1.1.1', 'b@x.com', 0);
    t.fail('1.1.1.1', 'c@x.com', 0);
    expect(t.check('1.1.1.1', 'd@x.com', 0)).toBe('too-many');
    expect(t.check('2.2.2.2', 'd@x.com', 0)).toBe('ok');
  });

  it('libera al terminar la ventana y un login correcto limpia la pareja', () => {
    const t = createLoginThrottle(2, 20, 1000);
    t.fail('1.1.1.1', 'a@x.com', 0);
    t.fail('1.1.1.1', 'a@x.com', 0);
    expect(t.check('1.1.1.1', 'a@x.com', 500)).toBe('locked');
    expect(t.check('1.1.1.1', 'a@x.com', 1000)).toBe('ok');

    t.fail('1.1.1.1', 'b@x.com', 2000);
    t.succeed('1.1.1.1', 'b@x.com');
    t.fail('1.1.1.1', 'b@x.com', 2000);
    expect(t.check('1.1.1.1', 'b@x.com', 2000)).toBe('ok');
  });
});

describe('DUMMY_HASH', () => {
  it('es un hash bcrypt válido de costo 10 (compare no falla ni responde al instante)', async () => {
    const bcrypt = (await import('bcryptjs')).default;
    const { DUMMY_HASH } = await import('./loginThrottle');
    expect(bcrypt.getRounds(DUMMY_HASH)).toBe(10);
    expect(await bcrypt.compare('demo123', DUMMY_HASH)).toBe(false);
  });
});
