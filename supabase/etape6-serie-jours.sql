-- =====================================================================
-- Educatio — étape 6 : série de jours, jokers, récompense et rappels
-- À coller dans Supabase : SQL Editor → New query → Run.
-- On peut le recoller sans risque : il ne recrée que ce qui manque.
--
-- Règles :
-- - Une journée est validée par une série d'au moins 10 questions
--   (conjugaison ou maths), quel que soit le score. On peut en faire
--   plusieurs par jour : toutes comptent dans la moyenne.
-- - Le parent choisit le nombre de journées d'affilée (30 par défaut),
--   le score moyen à obtenir (80 % par défaut) et la récompense. Au bout
--   des journées, si la moyenne de toutes les séries jouées atteint le
--   score demandé, l'enfant gagne la récompense.
-- - Un jour manqué remet la série à 0… sauf s'il reste un joker : le
--   joker est utilisé tout seul et la série continue. On gagne un joker
--   tous les 10 jours (10e, 20e…).
-- - Les jours sont comptés à l'heure de Paris.
-- =====================================================================

-- La date du jour, à Paris
create or replace function public.aujourdhui()
returns date language sql stable as $$ select (now() at time zone 'Europe/Paris')::date $$;

-- La série en cours (une ligne par enfant). Pas de lecture directe :
-- le code parent (haché) ne doit jamais sortir de la base.
create table if not exists public.serie_jours (
  user_id       uuid primary key references public.profils on delete cascade,
  jours         integer not null default 0,
  jokers        integer not null default 0,
  dernier_jour  date,
  debut         date,
  somme_pct     numeric not null default 0,   -- somme des pourcentages des séries jouées
  nb_series     integer not null default 0,
  recompense    text check (char_length(recompense) <= 120),
  seuil         integer not null default 80 check (seuil between 50 and 100),
  objectif      integer not null default 30 check (objectif between 5 and 100),  -- journées d'affilée à tenir
  code_parent   text,                         -- haché avec bcrypt
  essais_parent integer not null default 0,
  bloque_jusqu  timestamptz
);
alter table public.serie_jours add column if not exists objectif integer not null default 30 check (objectif between 5 and 100);
alter table public.serie_jours enable row level security;

-- Les séries de 30 jours terminées (réussies ou non)
create table if not exists public.series_jours_terminees (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references public.profils on delete cascade,
  fini_le    date not null,
  moyenne    integer not null,
  seuil      integer not null,
  objectif   integer not null default 30,
  reussie    boolean not null,
  recompense text
);
alter table public.series_jours_terminees add column if not exists objectif integer not null default 30;
alter table public.series_jours_terminees enable row level security;
drop policy if exists "Je vois mes séries de jours" on public.series_jours_terminees;
create policy "Je vois mes séries de jours" on public.series_jours_terminees
  for select to authenticated using (auth.uid() = user_id);

-- Compte une série terminée dans la série de jours (appelée par enregistrer_serie et enregistrer_maths)
create or replace function public.compter_serie_jour(p_uid uuid, p_score integer, p_longueur integer)
returns void language plpgsql security definer set search_path = public as $$
declare
  s public.serie_jours;
  d date := public.aujourdhui();
  manques integer;
  moy integer;
begin
  if p_longueur < 10 then return; end if;
  insert into public.serie_jours (user_id) values (p_uid) on conflict do nothing;
  select * into s from public.serie_jours where user_id = p_uid for update;
  if s.dernier_jour is distinct from d then
    manques := case when s.dernier_jour is null then 1000 else d - s.dernier_jour - 1 end;
    if manques > s.jokers then
      -- Première série, ou trop de jours manqués : on repart de zéro
      s.jours := 0; s.jokers := 0; s.somme_pct := 0; s.nb_series := 0;
    else
      s.jokers := s.jokers - manques;  -- les jokers couvrent les jours manqués
    end if;
    if s.jours = 0 then s.debut := d; end if;
    s.jours := s.jours + 1;
    s.dernier_jour := d;
    if s.jours % 10 = 0 and s.jours < s.objectif then s.jokers := s.jokers + 1; end if;
  end if;
  s.somme_pct := s.somme_pct + 100.0 * p_score / p_longueur;
  s.nb_series := s.nb_series + 1;
  if s.jours >= s.objectif then
    moy := round(s.somme_pct / s.nb_series);
    insert into public.series_jours_terminees (user_id, fini_le, moyenne, seuil, objectif, reussie, recompense)
    values (p_uid, d, moy, s.seuil, s.objectif, moy >= s.seuil, s.recompense);
    s.jours := 0; s.jokers := 0; s.somme_pct := 0; s.nb_series := 0; s.debut := null;
  end if;
  update public.serie_jours set jours = s.jours, jokers = s.jokers, dernier_jour = s.dernier_jour,
    debut = s.debut, somme_pct = s.somme_pct, nb_series = s.nb_series
  where user_id = p_uid;
end $$;
revoke execute on function public.compter_serie_jour(uuid, integer, integer) from public, anon, authenticated;

-- Les deux fonctions d'enregistrement, inchangées, avec en plus le comptage de la série de jours
create or replace function public.enregistrer_serie(
  p_temps text[], p_exceptions boolean, p_score integer, p_longueur integer,
  p_record integer, p_erreurs jsonb, p_fautes jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Il faut être connecté';
  end if;
  if p_longueur < 1 or p_longueur > 50 or p_score < 0 or p_score > p_longueur then
    raise exception 'Série invalide';
  end if;
  insert into public.series (user_id, temps, exceptions, score, longueur, erreurs)
  values (auth.uid(), p_temps, coalesce(p_exceptions, false), p_score, p_longueur, coalesce(p_erreurs, '[]'::jsonb));
  update public.profils set
    series_jouees = series_jouees + 1,
    reponses      = reponses + p_longueur,
    bonnes        = bonnes + p_score,
    record        = greatest(record, least(coalesce(p_record, 0), 1000)),
    fautes        = coalesce(p_fautes, fautes)
  where id = auth.uid();
  perform public.compter_serie_jour(auth.uid(), p_score, p_longueur);
end $$;

create or replace function public.enregistrer_maths(
  p_exercice text, p_niveau integer, p_tables integer[], p_mode text, p_duree_choisie integer,
  p_score integer, p_longueur integer, p_duree_ms integer, p_erreurs jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Il faut être connecté'; end if;
  if p_exercice not in ('tables', 'mental', 'nombres') or p_mode not in ('serie', 'rebours')
     or (p_exercice <> 'tables' and (p_niveau is null or p_niveau not between 1 and 10))
     or (p_exercice = 'tables' and coalesce(array_length(p_tables, 1), 0) not between 1 and 12)
     or (p_mode = 'rebours' and (p_duree_choisie is null or p_duree_choisie not between 10 and 600))
     or p_longueur < 1 or p_longueur > 500 or p_score < 0 or p_score > p_longueur
     or p_duree_ms < 0 or p_duree_ms > 3600000 then
    raise exception 'Série invalide';
  end if;
  insert into public.series_maths (user_id, exercice, niveau, tables, mode, duree_choisie, score, longueur, duree_ms, erreurs)
  values (auth.uid(), p_exercice, case when p_exercice <> 'tables' then p_niveau end,
          case when p_exercice = 'tables' then p_tables else '{}' end,
          p_mode, case when p_mode = 'rebours' then p_duree_choisie end,
          p_score, p_longueur, p_duree_ms, coalesce(p_erreurs, '[]'::jsonb));
  perform public.compter_serie_jour(auth.uid(), p_score, p_longueur);
end $$;

-- Ce que l'appli affiche : la série telle qu'elle est aujourd'hui (jokers déjà utilisés, ou série perdue)
create or replace function public.ma_serie_jours()
returns json language plpgsql stable security definer set search_path = public as $$
declare
  s public.serie_jours;
  t public.series_jours_terminees;
  d date := public.aujourdhui();
  manques integer := 0;
  perdue boolean;
begin
  if auth.uid() is null then raise exception 'Il faut être connecté'; end if;
  select * into s from public.serie_jours where user_id = auth.uid();
  select * into t from public.series_jours_terminees where user_id = auth.uid() order by fini_le desc, id desc limit 1;
  if s.dernier_jour is not null then manques := greatest(0, d - s.dernier_jour - 1); end if;
  perdue := manques > coalesce(s.jokers, 0);
  return json_build_object(
    'jours',             case when perdue then 0 else coalesce(s.jours, 0) end,
    'jokers',            case when perdue then 0 else coalesce(s.jokers, 0) - manques end,
    'jokers_utilises',   case when perdue then 0 else manques end,
    'perdue',            case when perdue then s.jours else 0 end,
    'moyenne',           case when perdue or coalesce(s.nb_series, 0) = 0 then null else round(s.somme_pct / s.nb_series) end,
    'nb_series',         case when perdue then 0 else coalesce(s.nb_series, 0) end,
    'valide_aujourdhui', s.dernier_jour = d,
    'recompense',        s.recompense,
    'seuil',             coalesce(s.seuil, 80),
    'objectif',          coalesce(s.objectif, 30),
    'code_parent',       s.code_parent is not null,
    'terminee',          case when t.id is null then null else json_build_object(
                           'le', t.fini_le, 'moyenne', t.moyenne, 'seuil', t.seuil, 'objectif', t.objectif,
                           'reussie', t.reussie, 'recompense', t.recompense) end);
end $$;

-- Espace parent : la récompense, le score moyen et le nombre de journées, protégés par un code de 4 à 6 chiffres.
-- Le premier enregistrement choisit le code. 5 codes faux : bloqué 1 heure.
drop function if exists public.regler_parent(text, text, text, integer);
create or replace function public.regler_parent(p_code text, p_nouveau_code text, p_recompense text, p_seuil integer, p_objectif integer)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.serie_jours;
begin
  if auth.uid() is null then raise exception 'Il faut être connecté'; end if;
  if coalesce(p_code, '') !~ '^[0-9]{4,6}$' then return 'code_invalide'; end if;
  if p_seuil not between 50 and 100 or p_objectif not between 5 and 100 or char_length(coalesce(p_recompense, '')) > 120 then return 'reglage_invalide'; end if;
  insert into public.serie_jours (user_id) values (auth.uid()) on conflict do nothing;
  select * into s from public.serie_jours where user_id = auth.uid() for update;
  if s.bloque_jusqu > now() then return 'bloque'; end if;
  if s.code_parent is not null and s.code_parent <> crypt(p_code, s.code_parent) then
    update public.serie_jours set
      essais_parent = case when essais_parent + 1 >= 5 then 0 else essais_parent + 1 end,
      bloque_jusqu  = case when essais_parent + 1 >= 5 then now() + interval '1 hour' end
    where user_id = auth.uid();
    return 'mauvais_code';
  end if;
  update public.serie_jours set
    essais_parent = 0, bloque_jusqu = null,
    recompense = nullif(trim(p_recompense), ''),
    seuil = p_seuil,
    objectif = p_objectif,
    code_parent = case
      when s.code_parent is null then crypt(p_code, gen_salt('bf'))
      when coalesce(p_nouveau_code, '') ~ '^[0-9]{4,6}$' then crypt(p_nouveau_code, gen_salt('bf'))
      else code_parent end
  where user_id = auth.uid();
  return 'ok';
end $$;

revoke execute on function public.ma_serie_jours(), public.regler_parent(text, text, text, integer, integer) from public, anon;
grant  execute on function public.ma_serie_jours(), public.regler_parent(text, text, text, integer, integer) to authenticated;

-- ---------------------------------------------------------------------
-- Rappels (notifications) : les « adresses » de notification des appareils
-- ---------------------------------------------------------------------
create table if not exists public.abonnements_push (
  endpoint  text primary key,
  user_id   uuid not null references public.profils on delete cascade,
  p256dh    text not null,
  auth      text not null,
  cree_le   timestamptz not null default now()
);
alter table public.abonnements_push enable row level security;

-- Un rappel de chaque sorte au plus par jour et par enfant
create table if not exists public.rappels_envoyes (
  user_id  uuid not null references public.profils on delete cascade,
  jour     date not null,
  sorte    text not null,
  primary key (user_id, jour, sorte)
);
alter table public.rappels_envoyes enable row level security;

create or replace function public.enregistrer_abonnement(p_endpoint text, p_p256dh text, p_auth text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Il faut être connecté'; end if;
  if p_endpoint !~ '^https://' or char_length(p_endpoint) > 1000 or char_length(p_p256dh) > 200 or char_length(p_auth) > 100 then
    raise exception 'Abonnement invalide';
  end if;
  insert into public.abonnements_push (endpoint, user_id, p256dh, auth)
  values (p_endpoint, auth.uid(), p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, cree_le = now();
  -- 5 appareils au plus par enfant
  delete from public.abonnements_push a where a.user_id = auth.uid() and a.endpoint not in (
    select b.endpoint from public.abonnements_push b where b.user_id = auth.uid() order by b.cree_le desc limit 5);
end $$;

create or replace function public.supprimer_abonnement(p_endpoint text)
returns void language sql security definer set search_path = public as $$
  delete from public.abonnements_push where endpoint = p_endpoint and user_id = auth.uid()
$$;

revoke execute on function public.enregistrer_abonnement(text, text, text), public.supprimer_abonnement(text) from public, anon;
grant  execute on function public.enregistrer_abonnement(text, text, text), public.supprimer_abonnement(text) to authenticated;

-- Pour la fonction serveur « rappels » : les appareils des enfants qui n'ont pas encore validé
-- leur journée, avec l'état de leur série. Chaque enfant n'est rendu qu'une fois par jour et par sorte.
create or replace function public.rappels_a_envoyer(p_sorte text)
returns table (endpoint text, p256dh text, auth text, jours integer, jokers integer)
language sql security definer set search_path = public as $$
  delete from public.rappels_envoyes where jour < public.aujourdhui() - 7;
  with cibles as (
    insert into public.rappels_envoyes (user_id, jour, sorte)
    select p.id, public.aujourdhui(), p_sorte
    from public.profils p
    where p_sorte in ('premier', 'dernier')
      and exists (select 1 from public.abonnements_push a where a.user_id = p.id)
      and not exists (select 1 from public.serie_jours s where s.user_id = p.id and s.dernier_jour = public.aujourdhui())
    on conflict do nothing
    returning user_id
  )
  select a.endpoint, a.p256dh, a.auth,
    case when s.dernier_jour is null or public.aujourdhui() - s.dernier_jour - 1 > s.jokers then 0 else s.jours end,
    case when s.dernier_jour is null or public.aujourdhui() - s.dernier_jour - 1 > s.jokers then 0
         else s.jokers - (public.aujourdhui() - s.dernier_jour - 1) end
  from cibles c
  join public.abonnements_push a on a.user_id = c.user_id
  left join public.serie_jours s on s.user_id = c.user_id
$$;
revoke execute on function public.rappels_a_envoyer(text) from public, anon, authenticated;
grant  execute on function public.rappels_a_envoyer(text) to service_role;
