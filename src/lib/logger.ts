import pino from 'pino';
import { hostname } from 'node:os';

const isDev = import.meta.env?.DEV || process.env.NODE_ENV === 'development';

export const logger = pino({
  level: process.env.LOG_LEVEL || 'info',
  transport: isDev
    ? {
        target: 'pino-pretty',
        options: {
          colorize: true,
          translateTime: 'SYS:standard',
        },
      }
    : undefined, // En producción usamos JSON estructurado normal
  formatters: {
    level: (label) => ({ level: label.toUpperCase() }),
  },
  timestamp: pino.stdTimeFunctions.isoTime,
  // Cada línea lleva la versión desplegada (SHA del build) para cruzarla en CloudWatch;
  // ya no se publica en /api/health.
  base: { pid: process.pid, hostname: hostname(), version: process.env.APP_VERSION || 'dev' },
});
