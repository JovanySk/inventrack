/// <reference path="../.astro/types.d.ts" />
/// <reference types="astro/client" />

declare namespace App {
  interface Locals {
    userId: number;
    userRole: string;
    userName: string;
    permissions: string[];
    /** Id de la petición (cabecera X-Request-Id), lo asigna el middleware */
    requestId: string;
    /** IP real del cliente (respeta TRUST_PROXY), la asigna el middleware */
    clientIp: string;
  }
}
