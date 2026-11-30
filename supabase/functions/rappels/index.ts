// Educatio — fonction serveur « rappels » (Supabase Edge Function)
//
// Deux usages :
// 1. Appelée toutes les 30 minutes par pg_cron (etape6b-rappels-cron.sql). Elle n'envoie
//    quelque chose qu'à 18 h et à 20 h 30 (heure de Paris), et seulement aux enfants qui
//    n'ont pas encore validé leur journée. Un enfant ne reçoit chaque rappel qu'une fois
//    par jour : l'appeler à d'autres moments, ou plusieurs fois, ne fait rien de plus.
// 2. Bouton « M'envoyer une notification d'essai » de l'appli : envoie un message de test
//    aux appareils de l'enfant connecté (et à personne d'autre).
//
// Secrets à créer dans Supabase (Edge Functions → Secrets) : VAPID_PUBLIQUE, VAPID_PRIVEE,
// VAPID_CONTACT (ex. mailto:adresse@exemple.fr). SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY
// sont fournis automatiquement par Supabase.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import webpush from 'npm:web-push@3.6.7';

const base = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
webpush.setVapidDetails(Deno.env.get('VAPID_CONTACT') || 'mailto:contact@educatio.app',
  Deno.env.get('VAPID_PUBLIQUE')!, Deno.env.get('VAPID_PRIVEE')!);

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, content-type, apikey, x-client-info' };
const repondre = (corps: unknown, status = 200) => Response.json(corps, { status, headers: CORS });

type Abonnement = { endpoint: string; p256dh: string; auth: string };

// Minutes écoulées depuis minuit, à Paris (gère l'heure d'été toute seule)
function minutesParis(): number {
  const p = new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).formatToParts(new Date());
  return +p.find(x => x.type === 'hour')!.value * 60 + +p.find(x => x.type === 'minute')!.value;
}

function message(sorte: string, jours: number, jokers: number) {
  const j = `${jours} jour${jours > 1 ? 's' : ''}`;
  if (sorte === 'premier') return jours
    ? { title: `🔥 Série de ${j}`, body: 'Fais ta série du jour sur Educatio pour la continuer !' }
    : { title: '🔥 Commence ta série !', body: 'Une série de 10 questions aujourd\'hui, et c\'est parti !' };
  if (!jours) return { title: '⏰ Plus que quelques heures', body: 'Une petite série de 10 questions avant de dormir ?' };
  return jokers
    ? { title: `⏰ Ta série de ${j} t'attend`, body: 'Si tu ne joues pas ce soir, tu utiliseras un joker.' }
    : { title: `⏰ Dernière chance pour ta série de ${j} !`, body: 'Fais une série de 10 questions avant minuit, sinon elle repart à 0.' };
}

async function envoyer(liste: Abonnement[], contenu: object): Promise<number> {
  let n = 0;
  await Promise.all(liste.map(async a => {
    try {
      await webpush.sendNotification({ endpoint: a.endpoint, keys: { p256dh: a.p256dh, auth: a.auth } }, JSON.stringify(contenu), { TTL: 3 * 3600 });
      n++;
    } catch (e) {
      // Appareil désabonné (appli supprimée, notifications coupées) : on l'oublie
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await base.from('abonnements_push').delete().eq('endpoint', a.endpoint);
    }
  }));
  return n;
}

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  const corps = await req.json().catch(() => ({}));

  // Notification d'essai, pour l'enfant connecté seulement
  if (corps.essai) {
    const jeton = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    const { data: { user } } = await base.auth.getUser(jeton);
    if (!user) return repondre({ erreur: 'non_connecte' }, 401);
    const { data } = await base.from('abonnements_push').select('endpoint, p256dh, auth').eq('user_id', user.id);
    const n = await envoyer(data || [], { title: '🔔 Ça marche !', body: 'Tu recevras les rappels de ta série ici.' });
    return repondre({ envoye: n });
  }

  // Rappels programmés
  const t = minutesParis();
  const sorte = t >= 18 * 60 && t < 18 * 60 + 30 ? 'premier' : t >= 20 * 60 + 30 && t < 21 * 60 ? 'dernier' : null;
  if (!sorte) return repondre({ envoye: 0, raison: 'pas l\'heure des rappels' });
  const { data, error } = await base.rpc('rappels_a_envoyer', { p_sorte: sorte });
  if (error) return repondre({ erreur: error.message }, 500);
  let n = 0;
  for (const r of data as (Abonnement & { jours: number; jokers: number })[]) n += await envoyer([r], message(sorte, r.jours, r.jokers));
  return repondre({ sorte, envoye: n });
});
