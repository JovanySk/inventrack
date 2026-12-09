-- Indice compuesto para las metricas por producto (salidas de 7 y 30 dias, ultima entrada).
-- Con cientos de productos y miles de movimientos evita recorrer toda la tabla en cada consulta.
CREATE INDEX IF NOT EXISTS idx_movimientos_producto_tipo_fecha
  ON movimientos_inventario (producto_id, tipo, fecha_creacion DESC);
