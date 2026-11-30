-- =====================================================================
-- Educatio — étape 6b : programmer les rappels
-- À coller dans Supabase : SQL Editor → New query → Run,
-- APRÈS avoir activé pg_cron et pg_net (Database → Extensions)
-- et déployé la fonction « rappels » (voir MISE-EN-ROUTE.md).
--
-- Appelle la fonction toutes les 30 minutes entre 15 h et 21 h (heure UTC).
-- C'est la fonction qui décide : elle n'envoie qu'à 18 h et à 20 h 30, heure
-- de Paris, été comme hiver, et jamais deux fois le même rappel le même jour.
-- =====================================================================

select cron.schedule(
  'rappels-educatio',
  '0,30 15-20 * * *',
  $$ select net.http_post(
       url := 'https://hiizshjoqqkopnokgndp.supabase.co/functions/v1/rappels',
       headers := '{"Content-Type": "application/json"}'::jsonb,
       body := '{}'::jsonb) $$
);

-- Pour arrêter les rappels : select cron.unschedule('rappels-educatio');
