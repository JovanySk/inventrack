import type { APIRoute } from 'astro';
import { serverError } from '@/lib/http';
import { db } from '@/db';
import { products } from '@/db/schema';
import { sql, and, eq } from 'drizzle-orm';
import { sendLowStockAlert, getEmailMode } from '@/lib/email';

// POST /api/alerts → revisa stock bajo y envía email.
// Requiere product:update (admin y empleado; nunca demo): ver src/lib/permissions.ts.
// La respuesta no incluye el correo destinatario.
export const POST: APIRoute = async (context) => {
  try {
    const lowStock = await db
      .select()
      .from(products)
      .where(and(eq(products.isActive, true), sql`${products.stock} <= ${products.minStock}`));

    if (lowStock.length === 0) {
      return new Response(
        JSON.stringify({ ok: true, message: 'Todos los productos tienen stock suficiente', count: 0 }),
        { headers: { 'Content-Type': 'application/json' } }
      );
    }

    const sent = await sendLowStockAlert(
      lowStock.map(p => ({
        id:       p.id,
        name:     p.name,
        sku:      p.sku ?? '',
        stock:    p.stock,
        minStock: p.minStock,
        unit:     p.unit ?? 'pza',
      }))
    );

    return new Response(
      JSON.stringify({
        ok:      true,
        sent,
        count:   lowStock.length,
        mode:    getEmailMode(),
        message: !sent
          ? 'No se pudo enviar la alerta. Revisa la configuración de correo.'
          : getEmailMode() === 'log'
            ? `Modo registro: alerta de ${lowStock.length} productos escrita en la consola del servidor. No se envió ningún correo.`
            : `Alerta enviada: ${lowStock.length} productos con stock bajo`,
        products: lowStock.map(p => ({ id: p.id, name: p.name, stock: p.stock, minStock: p.minStock })),
      }),
      { headers: { 'Content-Type': 'application/json' } }
    );
  } catch (err) {
    return serverError(err, context, 'Error revisando el stock bajo');
  }
};
