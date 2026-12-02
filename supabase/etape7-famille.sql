-- =====================================================================
-- Educatio — étape 7 : comptes parent et enfant, famille, séries à faire
-- À coller dans Supabase : SQL Editor → New query → Run.
-- (Les étapes 1 à 6 doivent être installées avant.)
--
-- - Deux types de compte : enfant (par défaut, tous les comptes existants)
--   et parent. Un parent joue aussi, mais n'a pas d'amis enfants : un
--   enfant ne peut jamais ajouter un parent en ami, ni l'inverse.
-- - Un parent est lié à ses enfants : soit il crée lui-même le compte de
--   l'enfant (fonction serveur « comptes »), soit l'enfant saisit un code
--   famille donné par le parent (valable 24 heures).
-- - Un parent lié voit tout l'historique de l'enfant (avec les erreurs),
--   ses amis et leur pourcentage de réussite, règle sa série de jours,
--   et lui donne des séries à faire (matière, nombre de questions,
--   pourcentage de réussite à obtenir).
-- =====================================================================

-- ---------- Type de compte ----------
alter table public.profils add column if not exists type text not null default 'enfant' check (type in ('enfant', 'parent'));

-- À l'inscription, le profil garde aussi le type choisi
create or replace function public.nouveau_profil()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  c text;
begin
  loop
    c := public.code_ami_aleatoire();
    exit when not exists (select 1 from public.profils where code_ami = c);
  end loop;
  insert into public.profils (id, pseudo, code_ami, type)
  values (new.id, new.raw_user_meta_data ->> 'pseudo', c,
          case when new.raw_user_meta_data ->> 'type' = 'parent' then 'parent' else 'enfant' end);
  return new;
end $$;

-- ---------- Liens parent → enfant ----------
create table if not exists public.liens_famille (
  parent_id uuid not null references public.profils on delete cascade,
  enfant_id uuid not null references public.profils on delete cascade,
  cree_le   timestamptz not null default now(),
  primary key (parent_id, enfant_id),
  check (parent_id <> enfant_id)
);
alter table public.liens_famille enable row level security;

create table if not exists public.codes_famille (
  code      text primary key,
  parent_id uuid not null references public.profils on delete cascade,
  expire_le timestamptz not null
);
alter table public.codes_famille enable row level security;

create table if not exists public.essais_famille (
  user_id  uuid not null,
  essai_le timestamptz not null default now()
);
alter table public.essais_famille enable row level security;

create or replace function public.est_parent_de(p_enfant uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.liens_famille where parent_id = auth.uid() and enfant_id = p_enfant)
$$;

create or replace function public.est_parent()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profils where id = auth.uid() and type = 'parent')
$$;

-- Le parent obtient un code famille (valable 24 h) à donner à son enfant
create or replace function public.creer_code_famille()
returns json language plpgsql security definer set search_path = public as $$
declare
  c text;
  fin timestamptz := now() + interval '24 hours';
begin
  if not public.est_parent() then raise exception 'pas_parent'; end if;
  delete from public.codes_famille where parent_id = auth.uid() or expire_le < now();
  loop
    c := public.code_ami_aleatoire();
    exit when not exists (select 1 from public.codes_famille where code = c);
  end loop;
  insert into public.codes_famille (code, parent_id, expire_le) values (c, auth.uid(), fin);
  return json_build_object('code', c, 'expire_le', fin);
end $$;

-- L'enfant saisit le code : il est lié au parent. Renvoie « etat:pseudo du parent ».
create or replace function public.utiliser_code_famille(p_code text)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_moi uuid := auth.uid();
  v_parent uuid;
  v_pseudo text;
begin
  if v_moi is null then raise exception 'Il faut être connecté'; end if;
  if public.est_parent() then return 'parent:'; end if;
  delete from public.essais_famille where essai_le < now() - interval '1 day';
  if (select count(*) from public.essais_famille where user_id = v_moi and essai_le > now() - interval '1 hour') >= 10 then
    return 'trop_essais:';
  end if;
  select c.parent_id, p.pseudo into v_parent, v_pseudo
  from public.codes_famille c join public.profils p on p.id = c.parent_id
  where c.code = upper(trim(p_code)) and c.expire_le > now();
  if v_parent is null then
    insert into public.essais_famille (user_id) values (v_moi);
    return 'introuvable:';
  end if;
  if exists (select 1 from public.liens_famille where parent_id = v_parent and enfant_id = v_moi) then return 'deja:' || v_pseudo; end if;
  if (select count(*) from public.liens_famille where enfant_id = v_moi) >= 4 then return 'trop_parents:'; end if;
  if (select count(*) from public.liens_famille where parent_id = v_parent) >= 10 then return 'trop_enfants:'; end if;
  insert into public.liens_famille (parent_id, enfant_id) values (v_parent, v_moi);
  delete from public.codes_famille where code = upper(trim(p_code));
  return 'ok:' || v_pseudo;
end $$;

-- L'enfant voit qui sont ses parents liés
create or replace function public.mes_parents()
returns table (pseudo text, lie_le timestamptz)
language sql stable security definer set search_path = public as $$
  select p.pseudo, l.cree_le from public.liens_famille l join public.profils p on p.id = l.parent_id
  where l.enfant_id = auth.uid() order by l.cree_le
$$;

-- ---------- Amis : jamais entre un parent et un enfant ----------
create or replace function public.demander_ami(p_code text)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_moi    uuid := auth.uid();
  v_ami    uuid;
  v_pseudo text;
  v_lien   public.amities%rowtype;
begin
  if v_moi is null then raise exception 'Il faut être connecté'; end if;
  delete from essais_code where essai_le < now() - interval '1 day';
  if (select count(*) from essais_code where user_id = v_moi and essai_le > now() - interval '1 hour') >= 10 then
    return 'trop_essais:';
  end if;

  select id, pseudo into v_ami, v_pseudo from profils where code_ami = upper(trim(p_code));
  if v_ami is null then
    insert into essais_code (user_id) values (v_moi);
    return 'introuvable:';
  end if;
  if v_ami = v_moi then return 'soi_meme:'; end if;
  if exists (select 1 from profils where id in (v_moi, v_ami) and type = 'parent') then return 'parent:'; end if;

  select * into v_lien from amities
  where least(demandeur, destinataire) = least(v_moi, v_ami)
    and greatest(demandeur, destinataire) = greatest(v_moi, v_ami);
  if found then
    if v_lien.statut = 'acceptee' then return 'deja_amis:' || v_pseudo; end if;
    if v_lien.destinataire = v_moi then
      update amities set statut = 'acceptee' where id = v_lien.id;
      return 'acceptee:' || v_pseudo;
    end if;
    return 'deja_demandee:' || v_pseudo;
  end if;

  insert into amities (demandeur, destinataire) values (v_moi, v_ami);
  return 'envoyee:' || v_pseudo;
end $$;

-- ---------- Série de jours : lisible par l'enfant et par ses parents ----------
create or replace function public.etat_serie_jours(p_uid uuid)
returns json language plpgsql stable security definer set search_path = public as $$
declare
  s public.serie_jours;
  t public.series_jours_terminees;
  d date := public.aujourdhui();
  manques integer := 0;
  perdue boolean;
begin
  select * into s from public.serie_jours where user_id = p_uid;
  select * into t from public.series_jours_terminees where user_id = p_uid order by fini_le desc, id desc limit 1;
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
    'a_parent',          exists (select 1 from public.liens_famille where enfant_id = p_uid),
    'terminee',          case when t.id is null then null else json_build_object(
                           'le', t.fini_le, 'moyenne', t.moyenne, 'seuil', t.seuil, 'objectif', t.objectif,
                           'reussie', t.reussie, 'recompense', t.recompense) end);
end $$;
revoke execute on function public.etat_serie_jours(uuid) from public, anon, authenticated;

create or replace function public.ma_serie_jours()
returns json language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Il faut être connecté'; end if;
  return public.etat_serie_jours(auth.uid());
end $$;

-- Le parent règle la série de jours de son enfant (ou la sienne)
create or replace function public.regler_serie_enfant(p_enfant uuid, p_objectif integer, p_seuil integer, p_recompense text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not (public.est_parent_de(p_enfant) or (p_enfant = auth.uid() and public.est_parent())) then raise exception 'pas_parent'; end if;
  if p_objectif not between 5 and 100 or p_seuil not between 50 and 100 or char_length(coalesce(p_recompense, '')) > 120 then
    raise exception 'Réglage invalide';
  end if;
  insert into public.serie_jours (user_id) values (p_enfant) on conflict do nothing;
  update public.serie_jours set objectif = p_objectif, seuil = p_seuil, recompense = nullif(trim(p_recompense), '')
  where user_id = p_enfant;
end $$;

-- ---------- Séries à faire (données par le parent) ----------
create table if not exists public.devoirs (
  id           bigint generated always as identity primary key,
  parent_id    uuid not null references public.profils on delete cascade,
  enfant_id    uuid not null references public.profils on delete cascade,
  matiere      text not null check (matiere in ('conj', 'tables', 'mental', 'nombres')),
  reglages     jsonb not null default '{}'::jsonb,   -- temps et groupes, tables, ou niveau
  nb_questions integer not null check (nb_questions between 5 and 50),
  seuil        integer not null check (seuil between 0 and 100),
  quotidien    boolean not null default false,       -- à refaire chaque jour
  echeance     date,
  note         text check (char_length(note) <= 120),
  cree_le      timestamptz not null default now()
);
create index if not exists devoirs_par_enfant on public.devoirs (enfant_id, cree_le desc);
alter table public.devoirs enable row level security;

create table if not exists public.devoirs_essais (
  id        bigint generated always as identity primary key,
  devoir_id bigint not null references public.devoirs on delete cascade,
  jour      date not null default public.aujourdhui(),
  score     integer not null,
  longueur  integer not null,
  reussi    boolean not null,
  erreurs   jsonb not null default '[]'::jsonb,
  joue_le   timestamptz not null default now()
);
create index if not exists essais_par_devoir on public.devoirs_essais (devoir_id, joue_le desc);
alter table public.devoirs_essais enable row level security;

-- Le parent retire le lien (ses séries à faire pour cet enfant disparaissent aussi)
create or replace function public.delier_enfant(p_enfant uuid)
returns void language sql security definer set search_path = public as $$
  delete from public.devoirs where parent_id = auth.uid() and enfant_id = p_enfant;
  delete from public.liens_famille where parent_id = auth.uid() and enfant_id = p_enfant;
$$;

-- Les séries à faire d'un enfant, avec où il en est (pour une série quotidienne : aujourd'hui)
create or replace function public.devoirs_statut(p_enfant uuid)
returns table (id bigint, matiere text, reglages jsonb, nb_questions integer, seuil integer, quotidien boolean,
               echeance date, note text, cree_le timestamptz, parent text, essais integer, meilleur integer,
               reussi boolean, reussi_le timestamptz, dernier_essai timestamptz)
language sql stable security definer set search_path = public as $$
  select d.id, d.matiere, d.reglages, d.nb_questions, d.seuil, d.quotidien, d.echeance, d.note, d.cree_le, p.pseudo,
    (select count(*)::int from public.devoirs_essais e where e.devoir_id = d.id and (not d.quotidien or e.jour = public.aujourdhui())),
    (select max(round(100.0 * e.score / e.longueur))::int from public.devoirs_essais e
       where e.devoir_id = d.id and (not d.quotidien or e.jour = public.aujourdhui())),
    exists (select 1 from public.devoirs_essais e where e.devoir_id = d.id and e.reussi and (not d.quotidien or e.jour = public.aujourdhui())),
    (select max(e.joue_le) from public.devoirs_essais e where e.devoir_id = d.id and e.reussi),
    (select max(e.joue_le) from public.devoirs_essais e where e.devoir_id = d.id)
  from public.devoirs d join public.profils p on p.id = d.parent_id
  where d.enfant_id = p_enfant
  order by d.cree_le desc
$$;
revoke execute on function public.devoirs_statut(uuid) from public, anon, authenticated;

-- Pour l'enfant : sans les séries réussies depuis plus de 3 jours ni celles en retard depuis plus d'une semaine
create or replace function public.mes_devoirs()
returns table (id bigint, matiere text, reglages jsonb, nb_questions integer, seuil integer, quotidien boolean,
               echeance date, note text, cree_le timestamptz, parent text, essais integer, meilleur integer,
               reussi boolean, reussi_le timestamptz, dernier_essai timestamptz)
language sql stable security definer set search_path = public as $$
  select * from public.devoirs_statut(auth.uid()) d
  where (d.quotidien or not d.reussi or d.reussi_le > now() - interval '3 days')
    and (d.reussi or d.echeance is null or d.echeance >= public.aujourdhui() - 7)
$$;

-- Pour le parent : toutes les séries à faire de son enfant
create or replace function public.devoirs_enfant(p_enfant uuid)
returns table (id bigint, matiere text, reglages jsonb, nb_questions integer, seuil integer, quotidien boolean,
               echeance date, note text, cree_le timestamptz, parent text, essais integer, meilleur integer,
               reussi boolean, reussi_le timestamptz, dernier_essai timestamptz)
language sql stable security definer set search_path = public as $$
  select * from public.devoirs_statut(p_enfant) where public.est_parent_de(p_enfant)
$$;

create or replace function public.creer_devoir(p_enfant uuid, p_matiere text, p_reglages jsonb, p_nb_questions integer,
  p_seuil integer, p_quotidien boolean, p_echeance date, p_note text)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  v_id bigint;
begin
  if not public.est_parent_de(p_enfant) then raise exception 'pas_parent'; end if;
  if p_matiere not in ('conj', 'tables', 'mental', 'nombres') or p_nb_questions not between 5 and 50 or p_seuil not between 0 and 100
     or char_length(coalesce(p_note, '')) > 120 or char_length(coalesce(p_reglages, '{}'::jsonb)::text) > 2000 then
    raise exception 'Série invalide';
  end if;
  if (select count(*) from public.devoirs where enfant_id = p_enfant) >= 40 then raise exception 'trop_devoirs'; end if;
  insert into public.devoirs (parent_id, enfant_id, matiere, reglages, nb_questions, seuil, quotidien, echeance, note)
  values (auth.uid(), p_enfant, p_matiere, coalesce(p_reglages, '{}'::jsonb), p_nb_questions, p_seuil, coalesce(p_quotidien, false),
          p_echeance, nullif(trim(p_note), ''))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.supprimer_devoir(p_devoir bigint)
returns void language sql security definer set search_path = public as $$
  delete from public.devoirs d where d.id = p_devoir and public.est_parent_de(d.enfant_id)
$$;

-- L'enfant termine une série à faire : réussie si le pourcentage demandé est atteint
create or replace function public.terminer_devoir(p_devoir bigint, p_score integer, p_longueur integer, p_erreurs jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare
  d public.devoirs;
  ok boolean;
begin
  select * into d from public.devoirs where id = p_devoir and enfant_id = auth.uid();
  if not found then raise exception 'devoir_introuvable'; end if;
  if p_longueur < 1 or p_longueur > 100 or p_score < 0 or p_score > p_longueur then raise exception 'Série invalide'; end if;
  ok := 100 * p_score >= d.seuil * p_longueur;
  insert into public.devoirs_essais (devoir_id, score, longueur, reussi, erreurs)
  values (p_devoir, p_score, p_longueur, ok, coalesce(p_erreurs, '[]'::jsonb));
  return json_build_object('reussi', ok, 'pct', round(100.0 * p_score / p_longueur), 'seuil', d.seuil);
end $$;

-- ---------- Ce que voit le parent ----------
create or replace function public.mes_enfants()
returns table (enfant uuid, pseudo text, series_jouees integer, reponses integer, bonnes integer, record integer,
               maths_series integer, maths_questions integer, maths_bonnes integer, derniere timestamptz,
               serie json, devoirs_a_faire integer)
language sql stable security definer set search_path = public as $$
  select p.id, p.pseudo, p.series_jouees, p.reponses, p.bonnes, p.record,
    (select count(*)::int from public.series_maths m where m.user_id = p.id),
    (select coalesce(sum(m.longueur), 0)::int from public.series_maths m where m.user_id = p.id),
    (select coalesce(sum(m.score), 0)::int from public.series_maths m where m.user_id = p.id),
    greatest((select max(s.joue_le) from public.series s where s.user_id = p.id),
             (select max(m.joue_le) from public.series_maths m where m.user_id = p.id)),
    public.etat_serie_jours(p.id),
    (select count(*)::int from public.devoirs_statut(p.id) d where not d.reussi)
  from public.liens_famille l join public.profils p on p.id = l.enfant_id
  where l.parent_id = auth.uid()
  order by lower(p.pseudo)
$$;

-- Tout l'historique (conjugaison et maths, avec les erreurs), 30 séries à la fois.
-- Pour soi-même, ou pour un enfant lié.
create or replace function public.historique(p_joueur uuid, p_avant timestamptz default null)
returns table (matiere text, detail jsonb, score integer, longueur integer, duree_ms integer, erreurs jsonb, joue_le timestamptz)
language sql stable security definer set search_path = public as $$
  select h.matiere, h.detail, h.score, h.longueur, h.duree_ms, h.erreurs, h.joue_le from (
    select 'conj'::text as matiere, jsonb_build_object('temps', s.temps, 'exceptions', s.exceptions) as detail,
           s.score, s.longueur, null::integer as duree_ms, s.erreurs, s.joue_le
    from public.series s where s.user_id = p_joueur
    union all
    select m.exercice, jsonb_build_object('niveau', m.niveau, 'tables', m.tables, 'mode', m.mode, 'duree_choisie', m.duree_choisie),
           m.score, m.longueur, m.duree_ms, m.erreurs, m.joue_le
    from public.series_maths m where m.user_id = p_joueur
  ) h
  where (p_joueur = auth.uid() or public.est_parent_de(p_joueur))
    and h.joue_le < coalesce(p_avant, 'infinity'::timestamptz)
  order by h.joue_le desc
  limit 30
$$;

-- Les amis d'un enfant, avec leur pourcentage de réussite (conjugaison et maths)
create or replace function public.amis_enfant(p_enfant uuid)
returns table (pseudo text, series integer, questions integer, bonnes integer, derniere timestamptz)
language sql stable security definer set search_path = public as $$
  select p.pseudo,
    p.series_jouees + (select count(*)::int from public.series_maths m where m.user_id = p.id),
    p.reponses + (select coalesce(sum(m.longueur), 0)::int from public.series_maths m where m.user_id = p.id),
    p.bonnes + (select coalesce(sum(m.score), 0)::int from public.series_maths m where m.user_id = p.id),
    greatest((select max(s.joue_le) from public.series s where s.user_id = p.id),
             (select max(m.joue_le) from public.series_maths m where m.user_id = p.id))
  from public.amities a
  join public.profils p on p.id = case when a.demandeur = p_enfant then a.destinataire else a.demandeur end
  where a.statut = 'acceptee' and p_enfant in (a.demandeur, a.destinataire) and public.est_parent_de(p_enfant)
  order by lower(p.pseudo)
$$;

revoke execute on function public.creer_code_famille(), public.utiliser_code_famille(text), public.mes_parents(),
  public.delier_enfant(uuid), public.regler_serie_enfant(uuid, integer, integer, text), public.mes_devoirs(),
  public.devoirs_enfant(uuid), public.creer_devoir(uuid, text, jsonb, integer, integer, boolean, date, text),
  public.supprimer_devoir(bigint), public.terminer_devoir(bigint, integer, integer, jsonb), public.mes_enfants(),
  public.historique(uuid, timestamptz), public.amis_enfant(uuid), public.est_parent_de(uuid), public.est_parent()
  from public, anon;
grant execute on function public.creer_code_famille(), public.utiliser_code_famille(text), public.mes_parents(),
  public.delier_enfant(uuid), public.regler_serie_enfant(uuid, integer, integer, text), public.mes_devoirs(),
  public.devoirs_enfant(uuid), public.creer_devoir(uuid, text, jsonb, integer, integer, boolean, date, text),
  public.supprimer_devoir(bigint), public.terminer_devoir(bigint, integer, integer, jsonb), public.mes_enfants(),
  public.historique(uuid, timestamptz), public.amis_enfant(uuid), public.est_parent_de(uuid), public.est_parent()
  to authenticated;
