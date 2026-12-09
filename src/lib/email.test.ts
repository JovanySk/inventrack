import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';

vi.mock('./logger', () => ({
  logger: { info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

// SDK de SES simulado: sin red ni credenciales.
const sendMock = vi.fn();
const clientCtor = vi.fn();
vi.mock('@aws-sdk/client-sesv2', () => ({
  SESv2Client: class { constructor(cfg: unknown) { clientCtor(cfg); } send = sendMock; },
  SendEmailCommand: class { constructor(public input: any) {} },
}));

import { getEmailMode, formatSender, sendApprovalEmail, maskEmail } from './email';
import { logger } from './logger';

const VARS = ['EMAIL_MODE', 'RESEND_API_KEY', 'AWS_REGION', 'AWS_DEFAULT_REGION', 'SENDER_EMAIL', 'SENDER_NAME'];

describe('getEmailMode', () => {
  beforeEach(() => { for (const v of VARS) vi.stubEnv(v, ''); });
  afterEach(() => { vi.unstubAllEnvs(); });

  it('por defecto es log', () => {
    expect(getEmailMode()).toBe('log');
  });
  it('con RESEND_API_KEY es resend', () => {
    vi.stubEnv('RESEND_API_KEY', 're_x');
    expect(getEmailMode()).toBe('resend');
  });
  it('EMAIL_MODE=log gana aunque haya API key', () => {
    vi.stubEnv('RESEND_API_KEY', 're_x');
    vi.stubEnv('EMAIL_MODE', 'log');
    expect(getEmailMode()).toBe('log');
  });
  it('EMAIL_MODE=ses (sin importar mayúsculas) es ses, aunque haya API key de Resend', () => {
    vi.stubEnv('EMAIL_MODE', 'SES');
    expect(getEmailMode()).toBe('ses');
    vi.stubEnv('RESEND_API_KEY', 're_x');
    expect(getEmailMode()).toBe('ses');
  });
  it('un EMAIL_MODE desconocido no activa ses', () => {
    vi.stubEnv('EMAIL_MODE', 'aws');
    expect(getEmailMode()).toBe('log');
  });
});

describe('formatSender', () => {
  it('nombre ASCII entre comillas', () => {
    expect(formatSender('InvenTrack', 'noreply@x.com')).toBe('"InvenTrack" <noreply@x.com>');
  });
  it('nombre con acentos codificado en UTF-8', () => {
    expect(formatSender('Almacén', 'a@x.com')).toBe(`=?UTF-8?B?${Buffer.from('Almacén').toString('base64')}?= <a@x.com>`);
  });
  it('sin nombre usa solo el correo', () => {
    expect(formatSender('  ', 'a@x.com')).toBe('a@x.com');
  });
});

describe('envío con SES', () => {
  beforeEach(() => {
    for (const v of VARS) vi.stubEnv(v, '');
    vi.stubEnv('EMAIL_MODE', 'ses');
    vi.stubEnv('AWS_REGION', 'us-east-1');
    vi.stubEnv('SENDER_EMAIL', 'alertas@inventracx.cloud');
    vi.stubEnv('SENDER_NAME', 'InvenTrack');
    sendMock.mockReset();
    vi.mocked(logger.error).mockClear();
  });
  afterEach(() => { vi.unstubAllEnvs(); });

  it('envía HTML y texto con el remitente configurado y sin llaves', async () => {
    sendMock.mockResolvedValue({ MessageId: 'm-1' });
    expect(await sendApprovalEmail('ana@ejemplo.com', 'Ana')).toBe(true);
    expect(clientCtor).toHaveBeenLastCalledWith({ region: 'us-east-1' });
    const input = sendMock.mock.calls[0][0].input;
    expect(input.FromEmailAddress).toBe('"InvenTrack" <alertas@inventracx.cloud>');
    expect(input.Destination.ToAddresses).toEqual(['ana@ejemplo.com']);
    expect(input.Content.Simple.Body.Html.Data).toContain('<html');
    expect(input.Content.Simple.Body.Text.Data).toContain('Hola Ana');
  });

  it('si SES falla devuelve false sin lanzar y no registra el destinatario', async () => {
    const err = Object.assign(new Error('Email address is not verified: ana@ejemplo.com'), {
      name: 'MessageRejected', $metadata: { httpStatusCode: 400, requestId: 'r-1' },
    });
    sendMock.mockRejectedValue(err);
    await expect(sendApprovalEmail('ana@ejemplo.com', 'Ana')).resolves.toBe(false);
    expect(logger.error).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(vi.mocked(logger.error).mock.calls[0])).not.toContain('ana@ejemplo.com');
  });

  it('usa AWS_DEFAULT_REGION si no hay AWS_REGION', async () => {
    vi.stubEnv('AWS_REGION', '');
    vi.stubEnv('AWS_DEFAULT_REGION', 'us-west-2');
    sendMock.mockResolvedValue({ MessageId: 'm-2' });
    expect(await sendApprovalEmail('ana@ejemplo.com', 'Ana')).toBe(true);
    expect(clientCtor).toHaveBeenLastCalledWith({ region: 'us-west-2' });
  });
});

describe('maskEmail', () => {
  it('oculta la parte local y conserva el dominio', () => {
    expect(maskEmail('admin@empresa.com')).toBe('a***@empresa.com');
    expect(maskEmail('jo@sub.dominio.mx')).toBe('j***@sub.dominio.mx');
  });

  it('no revela nada si el valor no parece un correo', () => {
    expect(maskEmail('sin-arroba')).toBe('***');
    expect(maskEmail('@dominio.com')).toBe('***');
    expect(maskEmail('')).toBe('***');
  });
});
