import 'dotenv/config';
import { drizzle } from 'drizzle-orm/postgres-js';
import postgres from 'postgres';
import * as schema from './schema';
import { sslOption } from './ssl';

// Singleton para evitar múltiples conexiones en dev con HMR
const globalForDb = globalThis as unknown as { _db: ReturnType<typeof drizzle> | undefined };

// Opciones de SSL (DB_SSL / DB_SSL_CA_FILE): ver src/db/ssl.ts

// Tamaño máximo del pool (DB_POOL_MAX, por defecto 10)
function poolMax(): number {
  const value = parseInt(process.env.DB_POOL_MAX ?? '', 10);
  return Number.isFinite(value) && value > 0 ? value : 10;
}

function createDb() {
  const url = process.env.DATABASE_URL;
  if (!url) throw new Error('DATABASE_URL no está definida en las variables de entorno');

  const ssl = sslOption();

  const client = postgres(url, {
    max: poolMax(),
    idle_timeout: 20,
    connect_timeout: 30,
    ...(ssl !== undefined ? { ssl } : {}),
  });

  return drizzle(client, { schema });
}

export const db = globalForDb._db ?? createDb();

if (process.env.NODE_ENV !== 'production') {
  globalForDb._db = db;
}
