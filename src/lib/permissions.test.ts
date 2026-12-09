import { describe, expect, it } from 'vitest';
import { canAccessPage, canSeeAlertRecipient, canSendAlert, isAllowed, isStaticAssetPath, matchesPrefix, requiredPermission } from './permissions';

// Permisos sembrados en db/init.sql (permisos_rol)
const ROLES = {
  admin: ['product:read', 'product:create', 'product:update', 'product:delete', 'movement:read', 'movement:create', 'user:read', 'user:manage'],
  empleado: ['product:read', 'product:create', 'product:update', 'movement:read', 'movement:create'],
  demo: ['product:read', 'movement:read'],
};

const can = (role: keyof typeof ROLES, method: string, path: string) =>
  isAllowed(requiredPermission(method, path), ROLES[role]);

describe('matchesPrefix', () => {
  it('compara por segmentos completos, no por substring', () => {
    expect(matchesPrefix('/api/products', '/api/products')).toBe(true);
    expect(matchesPrefix('/api/products/5', '/api/products')).toBe(true);
    expect(matchesPrefix('/api/products/', '/api/products')).toBe(true);
    expect(matchesPrefix('/api/productsX', '/api/products')).toBe(false);
    expect(matchesPrefix('/api/categories/products', '/api/products')).toBe(false);
    expect(matchesPrefix('/api', '/api/products')).toBe(false);
  });

  it('normaliza codificación, mayúsculas y barras repetidas', () => {
    expect(matchesPrefix('/api/%63ategories', '/api/categories')).toBe(true);
    expect(matchesPrefix('/API/Categories', '/api/categories')).toBe(true);
    expect(matchesPrefix('/api//categories', '/api/categories')).toBe(true);
  });
});

describe('requiredPermission', () => {
  it.each([
    ['GET', '/api/products', 'product:read'],
    ['POST', '/api/products', 'product:create'],
    ['GET', '/api/products/7', 'product:read'],
    ['PUT', '/api/products/7', 'product:update'],
    ['DELETE', '/api/products/7', 'product:delete'],
    ['GET', '/api/movements', 'movement:read'],
    ['POST', '/api/movements', 'movement:create'],
    ['GET', '/api/xml', 'product:read'],
    ['POST', '/api/xml', 'product:create'],
    ['GET', '/api/categories', 'product:read'],
    ['POST', '/api/categories', 'product:create'],
    ['DELETE', '/api/categories', 'product:delete'],
    ['POST', '/api/alerts', 'product:update'],
    ['GET', '/api/dashboard', 'product:read'],
  ])('%s %s exige %s', (method, path, permission) => {
    expect(requiredPermission(method, path)).toEqual({ permission });
  });

  it('no distingue mayúsculas en el método y trata HEAD como GET', () => {
    expect(requiredPermission('delete', '/api/categories')).toEqual({ permission: 'product:delete' });
    expect(requiredPermission('HEAD', '/api/products')).toEqual({ permission: 'product:read' });
  });

  it('deniega por defecto los métodos que escriben en rutas o métodos fuera de la tabla', () => {
    expect(requiredPermission('POST', '/api/nueva-ruta')).toBe('deny');
    expect(requiredPermission('DELETE', '/api/dashboard')).toBe('deny');
    expect(requiredPermission('PATCH', '/api/products/7')).toBe('deny');
    expect(requiredPermission('PUT', '/api/categories')).toBe('deny');
    expect(requiredPermission('DELETE', '/api/movements')).toBe('deny');
    expect(requiredPermission('OPTIONS', '/api/products')).toBe('deny');
    expect(requiredPermission('POST', '/api/productsX')).toBe('deny');
  });

  it('las lecturas fuera de la tabla solo exigen sesión', () => {
    expect(requiredPermission('GET', '/api/logout')).toBe('authenticated');
  });
});

describe('permisos por rol', () => {
  it('demo solo lee: no crea, edita ni borra nada ni dispara correos', () => {
    expect(can('demo', 'GET', '/api/products')).toBe(true);
    expect(can('demo', 'GET', '/api/categories')).toBe(true);
    expect(can('demo', 'GET', '/api/movements')).toBe(true);
    expect(can('demo', 'GET', '/api/dashboard')).toBe(true);

    expect(can('demo', 'POST', '/api/categories')).toBe(false);
    expect(can('demo', 'DELETE', '/api/categories')).toBe(false);
    expect(can('demo', 'POST', '/api/alerts')).toBe(false);
    expect(can('demo', 'POST', '/api/products')).toBe(false);
    expect(can('demo', 'PUT', '/api/products/1')).toBe(false);
    expect(can('demo', 'DELETE', '/api/products/1')).toBe(false);
    expect(can('demo', 'DELETE', '/api/products/1.0')).toBe(false);
    expect(can('demo', 'POST', '/api/movements')).toBe(false);
    expect(can('demo', 'POST', '/api/xml')).toBe(false);
  });

  it('empleado crea y edita, pero no borra', () => {
    expect(can('empleado', 'POST', '/api/products')).toBe(true);
    expect(can('empleado', 'PUT', '/api/products/1')).toBe(true);
    expect(can('empleado', 'POST', '/api/movements')).toBe(true);
    expect(can('empleado', 'POST', '/api/xml')).toBe(true);
    expect(can('empleado', 'POST', '/api/categories')).toBe(true);
    expect(can('empleado', 'POST', '/api/alerts')).toBe(true);

    expect(can('empleado', 'DELETE', '/api/products/1')).toBe(false);
    expect(can('empleado', 'DELETE', '/api/categories')).toBe(false);
  });

  it('admin puede todo lo de la tabla, pero no métodos fuera de ella', () => {
    expect(can('admin', 'DELETE', '/api/products/1')).toBe(true);
    expect(can('admin', 'DELETE', '/api/categories')).toBe(true);
    expect(can('admin', 'POST', '/api/alerts')).toBe(true);
    expect(can('admin', 'POST', '/api/nueva-ruta')).toBe(false);
  });
});

describe('isStaticAssetPath', () => {
  it('nunca salta el middleware para rutas de /api, aunque lleven punto', () => {
    expect(isStaticAssetPath('/api/products/1.0')).toBe(false);
    expect(isStaticAssetPath('/api/products/1.js')).toBe(false);
    expect(isStaticAssetPath('/API/products/1.css')).toBe(false);
    expect(isStaticAssetPath('/api/xml')).toBe(false);
  });

  it('salta /_astro/ y archivos con extensión estática conocida', () => {
    expect(isStaticAssetPath('/_astro/index.abc123.js')).toBe(true);
    expect(isStaticAssetPath('/favicon.svg')).toBe(true);
    expect(isStaticAssetPath('/img/productos/foto.webp')).toBe(true);
  });

  it('no salta páginas ni rutas con un punto cualquiera', () => {
    expect(isStaticAssetPath('/productos')).toBe(false);
    expect(isStaticAssetPath('/usuarios.1')).toBe(false);
  });
});

describe('canAccessPage', () => {
  it('demo y empleado no ven /usuarios aunque la ruta venga codificada o con mayúsculas', () => {
    // Astro aplica decodeURI() antes de buscar la ruta: todas estas cargan usuarios.astro
    for (const path of ['/usuarios', '/usuarios/', '/%75suarios', '/usuario%73', '/%75%73%75%61%72%69%6f%73', '/USUARIOS', '//usuarios']) {
      expect(canAccessPage(path, ROLES.demo), path).toBe(false);
      expect(canAccessPage(path, ROLES.empleado), path).toBe(false);
      expect(canAccessPage(path, ROLES.admin), path).toBe(true);
    }
  });

  it('basta con user:read o con user:manage', () => {
    expect(canAccessPage('/usuarios', ['user:read'])).toBe(true);
    expect(canAccessPage('/usuarios', ['user:manage'])).toBe(true);
  });

  it('no afecta otras páginas ni rutas que solo comparten el prefijo de texto', () => {
    expect(canAccessPage('/', ROLES.demo)).toBe(true);
    expect(canAccessPage('/productos', ROLES.demo)).toBe(true);
    expect(canAccessPage('/usuariosX', ROLES.demo)).toBe(true);
  });
});

describe('página /alertas', () => {
  it('solo admin y empleado ven el correo destinatario real', () => {
    expect(canSeeAlertRecipient(ROLES.admin)).toBe(true);
    expect(canSeeAlertRecipient(ROLES.empleado)).toBe(true);
    expect(canSeeAlertRecipient(ROLES.demo)).toBe(false);
    expect(canSeeAlertRecipient([])).toBe(false);
  });

  it('el botón de enviar sigue la misma regla que POST /api/alerts', () => {
    expect(canSendAlert(ROLES.admin)).toBe(true);
    expect(canSendAlert(ROLES.empleado)).toBe(true);
    expect(canSendAlert(ROLES.demo)).toBe(false);
  });
});
