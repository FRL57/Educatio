-- =====================================================================
-- Educatio — étape 5 : maths (tables, calcul mental, nombres entiers et décimaux)
-- À coller dans Supabase : SQL Editor → New query → Run.
--
-- Une ligne par série de calculs terminée. Comme pour la conjugaison,
-- chaque enfant ne lit que ses propres séries, et l'écriture passe par
-- une fonction qui vérifie qui est connecté. « on delete cascade » :
-- « Supprimer mon compte » efface aussi ces séries.
-- =====================================================================

create table public.series_maths (
  id             bigint generated always as identity primary key,
  user_id        uuid not null references public.profils on delete cascade,
  exercice       text not null check (exercice in ('tables', 'mental', 'nombres')),
  niveau         integer check (niveau between 1 and 10),             -- calcul mental et nombres
  tables         integer[] not null default '{}',                     -- tables de multiplication
  mode           text not null check (mode in ('serie', 'rebours')),  -- 20 calculs chronométrés, ou compte à rebours
  duree_choisie  integer,                                             -- compte à rebours : durée choisie, en secondes
  score          integer not null,                                    -- bonnes réponses
  longueur       integer not null,                                    -- calculs posés
  duree_ms       integer not null,                                    -- temps total, pénalités comprises
  erreurs        jsonb   not null default '[]'::jsonb,
  joue_le        timestamptz not null default now()
);
create index series_maths_par_joueur on public.series_maths (user_id, joue_le desc);

alter table public.series_maths enable row level security;
create policy "Je vois mes séries de calcul" on public.series_maths
  for select to authenticated using (auth.uid() = user_id);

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
end $$;
revoke execute on function public.enregistrer_maths(text, integer, integer[], text, integer, integer, integer, integer, jsonb) from public, anon;
grant  execute on function public.enregistrer_maths(text, integer, integer[], text, integer, integer, integer, integer, jsonb) to authenticated;
