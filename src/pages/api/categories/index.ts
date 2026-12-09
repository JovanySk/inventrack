import type { APIRoute } from 'astro';
import { serverError } from '@/lib/http';
import { db } from '@/db';
import { categories, products } from '@/db/schema';
import { eq, count, asc } from 'drizzle-orm';

export const GET: APIRoute = async (context) => {
  try {
    const rows = await db
      .select({
        id:          categories.id,
        name:        categories.name,
        description: categories.description,
        createdAt:   categories.createdAt,
        productCount: count(products.id),
      })
      .from(categories)
      .leftJoin(products, eq(products.categoryId, categories.id))
      .groupBy(categories.id)
      .orderBy(asc(categories.name));

    return new Response(JSON.stringify(rows), {
      headers: { 'Content-Type': 'application/json' },
    });
  } catch (err) {
    return serverError(err, context, 'Error consultando categorías');
  }
};

export const POST: APIRoute = async (context) => {
  const { request } = context;
  try {
    const { name, description } = await request.json();
    if (!name) return new Response(JSON.stringify({ error: 'El nombre es requerido' }), { status: 400 });

    const [cat] = await db.insert(categories).values({ name, description }).returning();
    return new Response(JSON.stringify(cat), { status: 201 });
  } catch (err: any) {
    if (err.message.includes('unique')) {
      return new Response(JSON.stringify({ error: 'Ya existe una categoría con ese nombre' }), { status: 409 });
    }
    return serverError(err, context, 'Error creando categoría');
  }
};

export const DELETE: APIRoute = async (context) => {
  const { url } = context;
  try {
    const id = parseInt(url.searchParams.get('id') ?? '0');
    if (!id) return new Response(JSON.stringify({ error: 'ID requerido' }), { status: 400 });

    const [deleted] = await db.delete(categories).where(eq(categories.id, id)).returning();
    if (!deleted) return new Response(JSON.stringify({ error: 'Categoría no encontrada' }), { status: 404 });

    return new Response(JSON.stringify({ ok: true }));
  } catch (err) {
    return serverError(err, context, 'Error eliminando categoría');
  }
};
