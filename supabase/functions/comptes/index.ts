// Educatio — fonction serveur « comptes » (Supabase Edge Function)
//
// Ce que seul le serveur peut faire, pour un parent connecté :
// - creer_enfant  : créer le compte de son enfant (pseudo + mot de passe, sans e-mail
//                   pour l'enfant) et le lier tout de suite au parent ;
// - mdp_enfant    : changer le mot de passe d'un de ses enfants (s'il l'a oublié) ;
// - supprimer_enfant : supprimer le compte d'un de ses enfants, et toutes ses données.
//
// L'enfant n'a pas d'adresse à lui : son compte utilise l'adresse du parent avec un
// « + » (ex. papa+educatio-leo@gmail.com). Il se connecte avec son pseudo.
// SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont fournis automatiquement par Supabase.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const base = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, content-type, apikey, x-client-info' };
const repondre = (corps: unknown, status = 200) => Response.json(corps, { status, headers: CORS });
const PSEUDO_OK = /^[A-Za-z0-9_-]{3,20}$/;

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  const corps = await req.json().catch(() => ({}));

  // Qui appelle ? Il faut un parent connecté.
  const jeton = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
  const { data: { user } } = await base.auth.getUser(jeton);
  if (!user) return repondre({ erreur: 'non_connecte' }, 401);
  const { data: moi } = await base.from('profils').select('type').eq('id', user.id).maybeSingle();
  if (!moi || moi.type !== 'parent') return repondre({ erreur: 'pas_parent' }, 403);

  const estMonEnfant = async (enfant: string) => {
    const { data } = await base.from('liens_famille').select('enfant_id').eq('parent_id', user.id).eq('enfant_id', enfant).maybeSingle();
    return !!data;
  };

  if (corps.action === 'creer_enfant') {
    const pseudo = String(corps.pseudo || '').trim(), mdp = String(corps.mdp || '');
    if (!PSEUDO_OK.test(pseudo)) return repondre({ erreur: 'pseudo_invalide' });
    if (mdp.length < 8) return repondre({ erreur: 'mdp_court' });
    const { data: libre } = await base.rpc('pseudo_disponible', { p: pseudo });
    if (!libre) return repondre({ erreur: 'pseudo_pris' });
    const { count } = await base.from('liens_famille').select('enfant_id', { count: 'exact', head: true }).eq('parent_id', user.id);
    if ((count || 0) >= 10) return repondre({ erreur: 'trop_enfants' });
    const [local, domaine] = (user.email || '').split('@');
    if (!local || !domaine) return repondre({ erreur: 'email_parent' });
    const email = `${local}+educatio-${pseudo.toLowerCase()}@${domaine}`;
    const { data: cree, error } = await base.auth.admin.createUser({
      email, password: mdp, email_confirm: true, user_metadata: { pseudo, type: 'enfant' },
    });
    if (error || !cree.user) return repondre({ erreur: 'creation', detail: error?.message });
    const { error: e2 } = await base.from('liens_famille').insert({ parent_id: user.id, enfant_id: cree.user.id });
    if (e2) return repondre({ erreur: 'lien', detail: e2.message });
    return repondre({ ok: true, pseudo });
  }

  if (corps.action === 'mdp_enfant') {
    const enfant = String(corps.enfant || ''), mdp = String(corps.mdp || '');
    if (mdp.length < 8) return repondre({ erreur: 'mdp_court' });
    if (!(await estMonEnfant(enfant))) return repondre({ erreur: 'pas_ton_enfant' }, 403);
    const { error } = await base.auth.admin.updateUserById(enfant, { password: mdp });
    return repondre(error ? { erreur: 'mdp', detail: error.message } : { ok: true });
  }

  if (corps.action === 'supprimer_enfant') {
    const enfant = String(corps.enfant || '');
    if (!(await estMonEnfant(enfant))) return repondre({ erreur: 'pas_ton_enfant' }, 403);
    // Seulement un compte créé par ce parent (adresse « parent+educatio-… ») : un compte lié par code reste à l'enfant
    const { data: e } = await base.auth.admin.getUserById(enfant);
    const [local, domaine] = (user.email || '').split('@');
    if (!e.user?.email?.startsWith(`${local}+educatio-`) || !e.user.email.endsWith(`@${domaine}`)) return repondre({ erreur: 'pas_cree_par_toi' }, 403);
    await base.from('essais_code').delete().eq('user_id', enfant);
    const { error } = await base.auth.admin.deleteUser(enfant);
    return repondre(error ? { erreur: 'suppression', detail: error.message } : { ok: true });
  }

  return repondre({ erreur: 'action_inconnue' }, 400);
});
