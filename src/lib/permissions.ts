// ── Tabla de autorización de la API ──
// Función pura (sin Astro ni base de datos) para poder probarla con vitest.
// El middleware la consulta en cada petición a /api/ con sesión válida.

export type Permission =
  | 'product:read' | 'product:create' | 'product:update' | 'product:delete'
  | 'movement:read' | 'movement:create'
  | 'user:read' | 'user:manage';

// Resultado de la consulta:
//  - { permission }   la petición necesita ese permiso del token
//  - 'authenticated'  basta con una sesión válida (lecturas no listadas, p. ej. /api/logout)
//  - 'deny'           se rechaza siempre: método que escribe sobre una ruta que no está en la tabla
export type AccessRule = { permission: Permission } | 'authenticated' | 'deny';

interface RouteRule {
  prefix: string;                         // prefijo exacto, comparado por segmentos
  methods: Partial<Record<string, Permission>>;
}

// Cada prefijo cubre la ruta exacta y sus subrutas por segmento completo:
// '/api/products' cubre '/api/products' y '/api/products/5', pero NO '/api/productsX'.
// Si una petición coincide con varios prefijos, gana el más largo.
export const API_PERMISSIONS: readonly RouteRule[] = [
  {
    prefix: '/api/products',
    methods: { GET: 'product:read', POST: 'product:create', PUT: 'product:update', DELETE: 'product:delete' },
  },
  {
    prefix: '/api/movements',
    methods: { GET: 'movement:read', POST: 'movement:create' },
  },
  {
    // Importar XML crea productos
    prefix: '/api/xml',
    methods: { GET: 'product:read', POST: 'product:create' },
  },
  {
    // Las categorías se gestionan con los mismos permisos que los productos:
    // crear = empleado y admin; borrar (deja productos sin categoría) = solo admin.
    prefix: '/api/categories',
    methods: { GET: 'product:read', POST: 'product:create', DELETE: 'product:delete' },
  },
  {
    // Dispara un correo: solo quien puede modificar inventario (admin y empleado), nunca demo.
    prefix: '/api/alerts',
    methods: { POST: 'product:update' },
  },
  {
    prefix: '/api/dashboard',
    methods: { GET: 'product:read' },
  },
];

// Métodos de solo lectura: si la ruta no está en la tabla basta con estar autenticado.
// Cualquier otro método (POST, PUT, PATCH, DELETE u otros) se deniega por defecto.
const READ_METHODS = new Set(['GET', 'HEAD']);

// Divide la ruta en segmentos normalizados (sin vacíos, decodificados y en minúsculas)
// para que '/api/categories/', '/api//categories' o '/api/%63ategories' no esquiven la tabla.
export function pathSegments(pathname: string): string[] {
  return pathname
    .split('/')
    .filter(Boolean)
    .map(segment => {
      let decoded = segment;
      try {
        decoded = decodeURIComponent(segment);
      } catch {
        // Codificación inválida: se compara tal cual
      }
      return decoded.toLowerCase();
    });
}

// true si `pathname` es exactamente `prefix` o una subruta suya, comparando segmento a segmento
export function matchesPrefix(pathname: string, prefix: string): boolean {
  const path = pathSegments(pathname);
  const base = pathSegments(prefix);
  if (path.length < base.length) return false;
  return base.every((segment, i) => path[i] === segment);
}

// Regla de autorización para una petición autenticada a la API
export function requiredPermission(method: string, pathname: string): AccessRule {
  const verb = method.toUpperCase();
  // HEAD se autoriza igual que GET (Astro lo responde con el handler de GET)
  const lookup = verb === 'HEAD' ? 'GET' : verb;

  let best: RouteRule | undefined;
  for (const rule of API_PERMISSIONS) {
    if (!matchesPrefix(pathname, rule.prefix)) continue;
    if (!best || pathSegments(rule.prefix).length > pathSegments(best.prefix).length) best = rule;
  }

  const permission = best?.methods[lookup];
  if (permission) return { permission };

  return READ_METHODS.has(verb) ? 'authenticated' : 'deny';
}

// true si los permisos del token bastan para la regla
export function isAllowed(rule: AccessRule, permissions: readonly string[]): boolean {
  if (rule === 'deny') return false;
  if (rule === 'authenticated') return true;
  return permissions.includes(rule.permission);
}

// ── Páginas con permiso propio ──
// Basta con tener UNO de los permisos listados. Se compara con matchesPrefix (por segmentos,
// decodificado y en minúsculas) porque Astro aplica decodeURI() antes de buscar la ruta:
// con startsWith('/usuarios'), '/%75suarios' cargaba usuarios.astro sin el permiso.
export const PAGE_PERMISSIONS: readonly { prefix: string; anyOf: readonly Permission[] }[] = [
  { prefix: '/usuarios', anyOf: ['user:read', 'user:manage'] },
];

// true si los permisos del token permiten ver la página (las no listadas solo exigen sesión)
export function canAccessPage(pathname: string, permissions: readonly string[]): boolean {
  return PAGE_PERMISSIONS.every(rule =>
    !matchesPrefix(pathname, rule.prefix) || rule.anyOf.some(p => permissions.includes(p)));
}

// ── Datos sensibles dentro de páginas ──
// El correo destinatario de las alertas solo lo ven quienes pueden enviarlas
// (product:update, igual que POST /api/alerts) o administrar usuarios. Demo lo ve enmascarado.
export function canSeeAlertRecipient(permissions: readonly string[]): boolean {
  return permissions.includes('product:update') || permissions.includes('user:manage');
}

// true si los permisos permiten disparar el correo de alerta (misma regla que la API)
export function canSendAlert(permissions: readonly string[]): boolean {
  return isAllowed(requiredPermission('POST', '/api/alerts'), permissions);
}

// ── Atajo de assets estáticos en el middleware ──
// Solo se salta el middleware para /_astro/ y archivos con extensión estática conocida
// fuera de /api/. Antes bastaba con que la ruta tuviera un punto, y DELETE /api/products/1.0
// llegaba al handler sin sesión.
const STATIC_EXTENSION = /\.(?:css|js|mjs|map|svg|png|jpe?g|gif|webp|avif|ico|woff2?|ttf|otf|txt|webmanifest|xml)$/i;

export function isStaticAssetPath(pathname: string): boolean {
  if (matchesPrefix(pathname, '/api')) return false;
  if (pathname.startsWith('/_astro/')) return true;
  return STATIC_EXTENSION.test(pathname);
}
