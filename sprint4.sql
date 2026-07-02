-- Nivell 1:

-- Exercici 1:
-- Diagnòstic: consulta no optimitzada de transaccions d'Alemanya el 12/03/2022
SELECT *
FROM sprint3_silver.transactions_clean t
JOIN sprint3_silver.companies_clean c ON t.business_id = c.company_id
WHERE DATE(t.timestamp) = '2022-03-12'
  AND c.country = 'Germany';

-- Exercici 2:
-- Pas 1: Crear taula amb dates recents per evitar limitació del Sandbox
CREATE OR REPLACE TABLE sprint3_silver.transactions_recent AS
SELECT * EXCEPT(timestamp),
  TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL CAST(RAND() * 50 AS INT64) DAY) AS timestamp
FROM sprint3_silver.transactions_clean;

-- Pas 2: Crear taula optimitzada amb particions i clustering
CREATE OR REPLACE TABLE sprint3_gold.fact_transactions_optimized
PARTITION BY DATE(timestamp)
CLUSTER BY business_id
AS SELECT * FROM sprint3_silver.transactions_recent;

-- Exercici 3:
-- Pas 1: consulta sobre taula NO optimitzada
SELECT *
FROM sprint3_silver.transactions_recent
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY);

-- Pas 2: consulta sobre taula optimitzada amb particions
SELECT *
FROM sprint3_gold.fact_transactions_optimized
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY);

-- Exercici 4:
-- Crear vista materialitzada de vendes totals per dia
CREATE MATERIALIZED VIEW sprint3_gold.mv_daily_sales AS
SELECT
  DATE(timestamp) AS day,
  SUM(amount) AS total_sales
FROM sprint3_gold.fact_transactions_optimized
GROUP BY DATE(timestamp);

-- Consultar la vista materialitzada de vendes totals per dia
SELECT *
FROM sprint3_gold.mv_daily_sales
ORDER BY day;

-- Nivell 2:

-- Exercici 1:
-- Perfilat de clients VIP amb despesa acumulada superior a 500€
WITH VIP_Stats AS (
  SELECT
    user_id,
    ROUND(SUM(amount), 2) AS total_gastat,
    COUNT(transaction_id) AS num_compres,
    ROUND(AVG(amount), 2) AS tiquet_mig,
    ROUND(MAX(amount), 2) AS max_compra
  FROM sprint3_gold.fact_transactions_optimized
  GROUP BY user_id
  HAVING SUM(amount) > 500
)
SELECT
  u.user_id,
  CONCAT(u.name, ' ', u.surname) AS nom_complet,
  u.email,
  v.num_compres,
  v.tiquet_mig,
  v.max_compra,
  v.total_gastat
FROM sprint3_silver.users_combined u
JOIN VIP_Stats v ON u.user_id = v.user_id
ORDER BY v.total_gastat DESC;

-- Exercici 2:
-- Anàlisi de tendències: vendes d'avui vs ahir i creixement %
WITH vendes_cte AS (
  SELECT
    day,
    total_sales,
    LAG(total_sales) OVER (ORDER BY day) AS Vendes_Ahir
  FROM sprint3_gold.mv_daily_sales
)
SELECT
  day AS Data,
  total_sales AS Vendes_Avui,
  Vendes_Ahir,
  ROUND((total_sales - Vendes_Ahir) / Vendes_Ahir * 100, 2) AS Diff_Percentual
FROM vendes_cte;

-- Exercici 3:
-- Vendes acumulades Year To Date (YTD)
SELECT
  day AS Data,
  ROUND(total_sales, 2) AS Vendes_del_Dia,
  ROUND(
    SUM(total_sales) OVER (
      PARTITION BY EXTRACT(YEAR FROM day)
      ORDER BY day
      ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ), 2
  ) AS Vendes_Acumulades_YTD
FROM sprint3_gold.mv_daily_sales;

-- Exercici 4:
-- Usuaris amb 3a compra: dades, import 3a compra i mitjana de les 3 primeres
WITH compres_numerades AS (
  SELECT
    user_id,
    transaction_id,
    timestamp,
    amount,
    ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY timestamp) AS num_compra
  FROM sprint3_gold.fact_transactions_optimized
  QUALIFY num_compra <= 3
)
SELECT
  u.user_id,
  CONCAT(u.name, ' ', u.surname) AS nom_complet,
  u.email,
  MAX(IF(c.num_compra = 3, c.timestamp, NULL)) AS data_3a_compra,
  ROUND(MAX(IF(c.num_compra = 3, c.amount, NULL)), 2) AS import_3a_compra,
  ROUND(AVG(c.amount), 2) AS mitjana_3_primeres
FROM compres_numerades c
JOIN sprint3_silver.users_combined u ON c.user_id = u.user_id
GROUP BY u.user_id, u.name, u.surname, u.email
HAVING COUNT(c.transaction_id) = 3;

-- Nivell 3:

-- Exercici 1:
-- Taula desnormalitzada: una fila per cada producte venut
CREATE OR REPLACE TABLE sprint3_gold.dim_transactions_flat AS
SELECT
  t.transaction_id,
  t.timestamp,
  ROUND(t.amount, 2) AS total_ticket,
  p.product_id AS product_sku,
  p.name AS product_name,
  ROUND(p.price, 2) AS product_price
FROM sprint3_gold.fact_transactions_optimized t
CROSS JOIN UNNEST(t.product_ids) AS product_id_unnested
JOIN sprint3_silver.products_clean p ON product_id_unnested = p.product_id;

-- Exercici 2:
-- Top 5 productes més venuts
SELECT
  product_name,
  COUNT(*) AS unitats_venudes
FROM sprint3_gold.dim_transactions_flat
GROUP BY product_name
ORDER BY unitats_venudes DESC
LIMIT 5;

-- Exercici 3:
-- UDF persistent per calcular el preu amb IVA del 21%
CREATE OR REPLACE FUNCTION sprint3_gold.calculate_tax(amount FLOAT64)
RETURNS FLOAT64
AS (
  ROUND(amount * 1.21, 2)
);

-- Taula desnormalitzada amb preu i IVA inclòs (usant la UDF)
CREATE OR REPLACE TABLE sprint3_gold.dim_transactions_flat AS
SELECT
  t.transaction_id,
  t.timestamp,
  ROUND(t.amount, 2) AS total_ticket,
  p.product_id AS product_sku,
  p.name AS product_name,
  ROUND(p.price, 2) AS product_price,
  sprint3_gold.calculate_tax(p.price) AS product_price_tax_inc
FROM sprint3_gold.fact_transactions_optimized t
CROSS JOIN UNNEST(t.product_ids) AS product_id_unnested
JOIN sprint3_silver.products_clean p ON product_id_unnested = p.product_id;

