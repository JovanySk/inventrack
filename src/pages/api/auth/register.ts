import type { APIRoute } from 'astro';
import { jsonError, jsonResponse, serverError } from '@/lib/http';
import { createFixedWindowLimiter } from '@/lib/rateLimit';
import { db } from '../../../db';
import { users } from '../../../db/schema';
import { eq } from 'drizzle-orm';
import { sendConfirmationEmail } from '../../../lib/email';
import bcrypt from 'bcryptjs';

// Generar token aleatorio
function generateToken(): string {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    let token = '';
    const array = new Uint8Array(64);
    crypto.getRandomValues(array);
    for (const byte of array) {
        token += chars[byte % chars.length];
    }
    return token;
}

// El registro es público y envía correos: límites propios, más estrictos que el general
// del middleware (150 cada 15 min), para que no sirva para bombardear correos de terceros.
const HOUR_MS = 60 * 60 * 1000;
const registerByIp = createFixedWindowLimiter(5, HOUR_MS);
const registerByEmail = createFixedWindowLimiter(3, HOUR_MS);

const TOO_MANY = 'Demasiados intentos de registro. Intenta más tarde.';

// Respuesta idéntica exista o no el correo, para no permitir enumerar usuarios
const GENERIC_SUCCESS = {
    success: true,
    message: 'Si el correo no estaba registrado, te enviamos un enlace de confirmación.',
};

// Rol de las cuentas auto-registradas: solo lectura. El rol 'empleado' (escritura)
// solo lo asigna un administrador; antes cualquier visitante obtenía product:create,
// product:update y movement:create con solo confirmar su correo.
const SELF_REGISTER_ROLE = 'demo';

export const POST: APIRoute = async (context) => {
    const { request } = context;
    try {
        if (registerByIp.hit(context.locals.clientIp || 'desconocida')) {
            return jsonError(TOO_MANY, 429);
        }

        const body = await request.json();
        const { name, email, password } = body;

        // ─── Validaciones ───
        if (!name || !email || !password) {
            return new Response(JSON.stringify({
                error: 'Todos los campos son obligatorios'
            }), { status: 400, headers: { 'Content-Type': 'application/json' } });
        }

        if (name.trim().length < 2 || name.trim().length > 100) {
            return new Response(JSON.stringify({
                error: 'El nombre debe tener entre 2 y 100 caracteres'
            }), { status: 400, headers: { 'Content-Type': 'application/json' } });
        }

        const emailRegex = /^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$/;
        if (!emailRegex.test(email)) {
            return new Response(JSON.stringify({
                error: 'Correo electrónico inválido'
            }), { status: 400, headers: { 'Content-Type': 'application/json' } });
        }

        if (password.length < 8) {
            return new Response(JSON.stringify({
                error: 'La contraseña debe tener al menos 8 caracteres'
            }), { status: 400, headers: { 'Content-Type': 'application/json' } });
        }

        const normalizedEmail = email.toLowerCase().trim();
        if (registerByEmail.hit(normalizedEmail)) {
            return jsonError(TOO_MANY, 429);
        }

        // ─── Verificar email duplicado ───
        const existing = await db.select({ id: users.id })
            .from(users)
            .where(eq(users.email, email.toLowerCase().trim()))
            .limit(1);

        if (existing.length > 0) {
            // Misma respuesta que un registro nuevo: no se revela que el correo existe
            return jsonResponse(GENERIC_SUCCESS, 201);
        }

        // ─── Crear usuario (dentro de una transacción lógica para manejar el error de email) ───
        const passwordHash = await bcrypt.hash(password, 12);
        const confirmationToken = generateToken();
        const tokenExpiresAt = new Date(Date.now() + 24 * 60 * 60 * 1000); // 24 horas

        let newUser;
        try {
            const [insertedUser] = await db.insert(users).values({
                name: name.trim(),
                email: email.toLowerCase().trim(),
                passwordHash,
                role: SELF_REGISTER_ROLE,
                accountStatus: 'pendiente',
                emailConfirmed: false,
                confirmationToken,
                tokenExpiresAt,
                isActive: false,
            }).returning({ id: users.id, name: users.name, email: users.email });
            
            newUser = insertedUser;
        } catch (dbError) {
            return serverError(dbError, context, '[Register] Error al crear el usuario en la base de datos');
        }

        // ─── Enviar correo de confirmación ───
        const emailSent = await sendConfirmationEmail(newUser.email, newUser.name, confirmationToken);

        if (!emailSent) {
            // Si el email falla, borramos al usuario para evitar "usuarios fantasma"
            await db.delete(users).where(eq(users.id, newUser.id));
            console.error(`[Register] ❌ Falló el envío de email a ${newUser.email}. Usuario eliminado.`);
            
            return new Response(JSON.stringify({
                error: 'No se pudo enviar el correo de confirmación. Por favor, verifica que tu correo sea válido e intenta de nuevo.',
                requestId: context.locals.requestId,
            }), { status: 500, headers: { 'Content-Type': 'application/json' } });
        }

        console.log(`[Register] ✅ Usuario creado y email enviado: ${newUser.email}`);

        return jsonResponse(GENERIC_SUCCESS, 201);


    } catch (error) {
        return serverError(error, context, '[Register] Error no controlado');
    }
};