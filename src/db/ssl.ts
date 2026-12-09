import { readFileSync } from 'node:fs';

// SSL hacia la base de datos (Amazon RDS):
//  - DB_SSL_CA_FILE=/ruta/global-bundle.pem → cifra Y verifica el certificado del servidor con esa CA (recomendado)
//  - DB_SSL=require (o true / 1)            → cifra la conexión pero NO verifica el certificado
//                                             (postgres.js usa rejectUnauthorized=false)
//  - DB_SSL=false / 0 / disable o sin definir → sin SSL (desarrollo local con docker compose)
// Cualquier otro valor de DB_SSL lanza un error: es mejor no arrancar que conectarse en texto plano por un typo.
export type SslOption = 'require' | { ca: string; rejectUnauthorized: true } | undefined;

const SSL_ON = ['require', 'true', '1'];
const SSL_OFF = ['', 'false', '0', 'disable'];

export function sslOption(
  env: Record<string, string | undefined> = process.env,
  readCa: (path: string) => string = (path) => readFileSync(path, 'utf8'),
): SslOption {
  const caFile = env.DB_SSL_CA_FILE?.trim();
  if (caFile) {
    return { ca: readCa(caFile), rejectUnauthorized: true };
  }
  const mode = (env.DB_SSL ?? '').trim().toLowerCase();
  if (SSL_ON.includes(mode)) return 'require';
  if (SSL_OFF.includes(mode)) return undefined;
  throw new Error(
    `DB_SSL tiene un valor no reconocido ("${env.DB_SSL}"). Use require/true/1 o false/0/disable; ` +
    'para verificar el certificado use DB_SSL_CA_FILE.',
  );
}
