// ── Límite de frecuencia en memoria con ventana fija ──
// Pensado para endpoints públicos sensibles (p. ej. el registro, que envía correos).
// Es por proceso: con varias réplicas cada una lleva su propia cuenta.

export interface FixedWindowLimiter {
  /** Registra un intento para `key` y devuelve true si ya superó el límite */
  hit(key: string, now?: number): boolean;
  /** true si `key` ya agotó su cupo en la ventana actual, sin registrar un intento nuevo */
  isLimited(key: string, now?: number): boolean;
  /** Olvida la cuenta de `key` (p. ej. tras un login correcto) */
  clear(key: string): void;
  /** Vacía el estado (útil en pruebas) */
  reset(): void;
}

export function createFixedWindowLimiter(max: number, windowMs: number, maxKeys = 10_000): FixedWindowLimiter {
  const records = new Map<string, { count: number; resetTime: number }>();

  return {
    hit(key, now = Date.now()) {
      // Evita que el mapa crezca sin control si llegan muchas claves distintas
      if (records.size > maxKeys) {
        for (const [k, r] of records) if (r.resetTime <= now) records.delete(k);
        if (records.size > maxKeys) records.clear();
      }

      const record = records.get(key);
      if (!record || record.resetTime <= now) {
        records.set(key, { count: 1, resetTime: now + windowMs });
        return false;
      }
      if (record.count >= max) return true;
      record.count++;
      return false;
    },
    isLimited(key, now = Date.now()) {
      const record = records.get(key);
      return !!record && record.resetTime > now && record.count >= max;
    },
    clear(key) {
      records.delete(key);
    },
    reset() {
      records.clear();
    },
  };
}
