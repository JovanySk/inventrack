"""Chequeo externo de disponibilidad de InvenTrack.

Cada 5 minutos pide GET /api/health y publica dos metricas en CloudWatch:
  - InvenTrack/Disponible  (1 si respondio 200 con status "ok", 0 si no)
  - InvenTrack/LatenciaMs  (tiempo de respuesta)
La alarma "inventrack-sitio-caido" avisa por correo si falla dos veces seguidas.
"""
import json
import os
import time
import urllib.request

import boto3

cloudwatch = boto3.client("cloudwatch")
URL = os.environ["URL"]


def _revisar():
    inicio = time.monotonic()
    try:
        req = urllib.request.Request(URL, headers={"User-Agent": "inventrack-uptime/1.0"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            cuerpo = json.loads(resp.read().decode("utf-8"))
            ok = resp.status == 200 and cuerpo.get("status") == "ok"
            detalle = {"http": resp.status, "status": cuerpo.get("status"), "db": cuerpo.get("db")}
    except Exception as err:  # red, TLS, timeout, 5xx, JSON invalido
        ok = False
        detalle = {"error": type(err).__name__, "mensaje": str(err)[:200]}
    latencia = (time.monotonic() - inicio) * 1000
    return ok, latencia, detalle


def handler(event, context):
    ok, latencia, detalle = _revisar()
    dimension = [{"Name": "Endpoint", "Value": "health"}]
    cloudwatch.put_metric_data(
        Namespace="InvenTrack",
        MetricData=[
            {"MetricName": "Disponible", "Dimensions": dimension, "Value": 1 if ok else 0, "Unit": "Count"},
            {"MetricName": "LatenciaMs", "Dimensions": dimension, "Value": round(latencia, 1), "Unit": "Milliseconds"},
        ],
    )
    registro = {"ok": ok, "latencia_ms": round(latencia, 1), **detalle}
    print(json.dumps(registro))
    return registro
