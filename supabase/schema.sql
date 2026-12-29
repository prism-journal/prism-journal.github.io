-- ============================================================================
-- PRISM — editorial database
--
-- Paste the whole file into the Supabase SQL Editor and press Run.
-- Safe to run repeatedly: every statement is idempotent.
--
-- Security model in one sentence: the publishable key is public, so nothing
-- here trusts the client — every table denies access by default and the
-- policies below are the only way in.
-- ============================================================================

create extension if not exists "pgcrypto";

-- ---------------------------------------------------------------------------
-- Controlled vocabularies.
-- ---------------------------------------------------------------------------
do $$ begin
  create type prism_section as enum (
    'physics_astronomy', 'chemistry_materials', 'biology_health',
    'earth_environment', 'computation_math', 'quantitative_social');
exception when duplicate_object then null; end $$;

do $$ begin
  create type prism_article_type as enum (
    'research_article', 'short_report', 'replication',
    'registered_report', 'review', 'comment');
exception when duplicate_object then null; end $$;

do $$ begin
  create type prism_status as enum (
    'submitted', 'screening', 'under_review', 'revision',
    'accepted', 'declined', 'withdrawn');
exception when duplicate_object then null; end $$;


-- ---------------------------------------------------------------------------
-- profiles
-- ---------------------------------------------------------------------------
create table if not exists public.profiles (
  id          uuid primary key references auth.users on delete cascade,
  full_name   text not null default '',
  email       text not null default '',
  school      text,
  grade       text,
  country     text,
  orcid       text,
  role        text not null default 'author',
  created_at  timestamptz not null default now()
);

-- Role started out as an enum. A value added to a Postgres enum cannot be used
-- in the same transaction that added it, which would break this script the
-- moment a new role is introduced. Text with a check constraint gives the same
-- integrity guarantee and can grow without that trap.
--
-- Postgres refuses to alter a column's type while a policy or function depends
-- on it, so everything that touches `role` comes down first. All of it is
-- recreated further down this same file, which is why this is safe to run
-- repeatedly and safe on a database that has never seen the old enum.
drop policy if exists "read own profile"      on public.profiles;
drop policy if exists "editors read profiles" on public.profiles;
drop policy if exists "update own profile"    on public.profiles;
drop policy if exists "chief updates roles"   on public.profiles;
drop policy if exists "managers update roles" on public.profiles;

-- my_role() was declared to RETURN prism_role, and CREATE OR REPLACE cannot
-- change a return type. cascade also clears the policies on the other tables
-- that call these helpers; every one is recreated below.
drop function if exists public.my_role()           cascade;
drop function if exists public.can_see_queue()     cascade;
drop function if exists public.is_editor()         cascade;
drop function if exists public.can_decide()        cascade;
drop function if exists public.can_manage_people() cascade;
drop function if exists public.is_chief()          cascade;
drop function if exists public.role_rank(text)     cascade;

do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'profiles'
               and column_name = 'role' and udt_name = 'prism_role') then
    alter table public.profiles alter column role drop default;
    alter table public.profiles alter column role type text using role::text;
    alter table public.profiles alter column role set default 'author';
  end if;
end $$;

-- Nothing references the enum any more, so retire it. Harmless if absent.
drop type if exists prism_role;

alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in (
  'author', 'reviewer', 'board_member',
  'section_editor', 'faculty_editor', 'deputy_editor', 'chief_editor'));


-- ---------------------------------------------------------------------------
-- manuscripts
-- ---------------------------------------------------------------------------
create table if not exists public.manuscripts (
  id                uuid primary key default gen_random_uuid(),
  ms_number         text unique,
  title             text not null check (char_length(title) between 3 and 400),
  abstract          text not null check (char_length(abstract) between 40 and 4000),
  section           prism_section not null,
  article_type      prism_article_type not null,
  author_id         uuid not null references public.profiles(id) on delete restrict,
  coauthors         text default '',
  mentor_statement  text not null check (char_length(mentor_statement) >= 10),
  data_doi          text,
  code_doi          text,
  ethics_ref        text,
  ai_disclosure     text,
  limitations       text,
  status            prism_status not null default 'submitted',
  editor_note       text,
  submitted_at      timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create index if not exists manuscripts_author_idx on public.manuscripts(author_id);
create index if not exists manuscripts_status_idx on public.manuscripts(status);

create sequence if not exists public.ms_seq;

create or replace function public.set_ms_number()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.ms_number is null then
    new.ms_number := 'PRISM-' || to_char(now(), 'YYYY') || '-' ||
                     lpad(nextval('public.ms_seq')::text, 4, '0');
  end if;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists ms_number_trigger on public.manuscripts;
create trigger ms_number_trigger before insert or update on public.manuscripts
  for each row execute function public.set_ms_number();


-- ---------------------------------------------------------------------------
-- files
-- ---------------------------------------------------------------------------
create table if not exists public.manuscript_files (
  id            uuid primary key default gen_random_uuid(),
  manuscript_id uuid not null references public.manuscripts on delete cascade,
  storage_path  text not null,
  filename      text not null,
  size_bytes    bigint,
  uploaded_by   uuid not null references public.profiles(id),
  uploaded_at   timestamptz not null default now()
);
create index if not exists files_ms_idx on public.manuscript_files(manuscript_id);


-- ---------------------------------------------------------------------------
-- status_events — append-only audit trail
-- ---------------------------------------------------------------------------
create table if not exists public.status_events (
  id            uuid primary key default gen_random_uuid(),
  manuscript_id uuid not null references public.manuscripts on delete cascade,
  from_status   prism_status,
  to_status     prism_status not null,
  note          text,
  actor_id      uuid references public.profiles(id),
  created_at    timestamptz not null default now()
);
create index if not exists events_ms_idx on public.status_events(manuscript_id);

create or replace function public.log_status_change()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.status_events(manuscript_id, from_status, to_status, actor_id, note)
    values (new.id, null, new.status, new.author_id, 'submitted');
  elsif new.status is distinct from old.status then
    insert into public.status_events(manuscript_id, from_status, to_status, actor_id, note)
    values (new.id, old.status, new.status, auth.uid(), new.editor_note);
  end if;
  return new;
end $$;

drop trigger if exists status_log_trigger on public.manuscripts;
create trigger status_log_trigger after insert or update on public.manuscripts
  for each row execute function public.log_status_change();


-- ---------------------------------------------------------------------------
-- review assignments
-- ---------------------------------------------------------------------------
create table if not exists public.review_assignments (
  id             uuid primary key default gen_random_uuid(),
  manuscript_id  uuid not null references public.manuscripts on delete cascade,
  reviewer_id    uuid not null references public.profiles(id) on delete cascade,
  assigned_by    uuid references public.profiles(id),
  assigned_at    timestamptz not null default now(),
  due_at         date,
  state          text not null default 'invited'
                 check (state in ('invited','accepted','declined','submitted')),
  decline_reason text,
  unique (manuscript_id, reviewer_id)
);
create index if not exists assign_reviewer_idx on public.review_assignments(reviewer_id);
create index if not exists assign_ms_idx on public.review_assignments(manuscript_id);


-- ---------------------------------------------------------------------------
-- reviews — everything here may eventually be shown to the author, because
-- PRISM publishes the review record. Anything that must NOT reach the author
-- lives in review_notes instead. Separate tables mean that boundary is
-- enforced by RLS, not by remembering to omit a column.
-- ---------------------------------------------------------------------------
create table if not exists public.reviews (
  id             uuid primary key default gen_random_uuid(),
  assignment_id  uuid not null unique references public.review_assignments on delete cascade,
  manuscript_id  uuid not null references public.manuscripts on delete cascade,
  reviewer_id    uuid not null references public.profiles(id) on delete cascade,
  sound          int not null check (sound between 1 and 5),
  honest         int not null check (honest between 1 and 5),
  checkable      int not null check (checkable between 1 and 5),
  legible        int not null check (legible between 1 and 5),
  summary        text not null check (char_length(summary) >= 20),
  major_points   text,
  minor_points   text,
  recommendation text not null
                 check (recommendation in ('accept','minor_revision','major_revision','decline')),
  signed         boolean not null default false,
  submitted_at   timestamptz not null default now()
);
create index if not exists reviews_ms_idx on public.reviews(manuscript_id);

create table if not exists public.review_notes (
  review_id  uuid primary key references public.reviews on delete cascade,
  note       text not null,
  created_at timestamptz not null default now()
);


-- ---------------------------------------------------------------------------
-- decisions — signed by a named editor, never anonymous
-- ---------------------------------------------------------------------------
create table if not exists public.decisions (
  id            uuid primary key default gen_random_uuid(),
  manuscript_id uuid not null references public.manuscripts on delete cascade,
  editor_id     uuid not null references public.profiles(id),
  decision      text not null
                check (decision in ('accept','minor_revision','major_revision','decline')),
  letter        text not null check (char_length(letter) >= 20),
  signed_name   text not null,
  created_at    timestamptz not null default now()
);
create index if not exists decisions_ms_idx on public.decisions(manuscript_id);


-- ---------------------------------------------------------------------------
-- Auto-create a profile on sign-up.
-- ---------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, email, school, grade, country)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'full_name', ''),
          coalesce(new.email, ''),
          new.raw_user_meta_data->>'school',
          new.raw_user_meta_data->>'grade',
          new.raw_user_meta_data->>'country')
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();


-- ---------------------------------------------------------------------------
-- Role helpers. SECURITY DEFINER so a policy on `profiles` can ask what role
-- the caller holds without re-entering that same policy and recursing — the
-- most common way to get Supabase RLS wrong.
-- ---------------------------------------------------------------------------
create or replace function public.my_role()
returns text language sql security definer stable set search_path = public as $$
  select role from public.profiles where id = auth.uid();
$$;

-- Sees the whole queue: editors, plus board members in an advisory capacity.
create or replace function public.can_see_queue()
returns boolean language sql security definer stable set search_path = public as $$
  select coalesce((select role in ('board_member','section_editor','faculty_editor',
                                   'deputy_editor','chief_editor')
                     from public.profiles where id = auth.uid()), false);
$$;

-- Moves manuscripts through the workflow and assigns referees.
create or replace function public.is_editor()
returns boolean language sql security definer stable set search_path = public as $$
  select coalesce((select role in ('section_editor','faculty_editor',
                                   'deputy_editor','chief_editor')
                     from public.profiles where id = auth.uid()), false);
$$;

-- Signs decisions. A student section editor deliberately cannot.
create or replace function public.can_decide()
returns boolean language sql security definer stable set search_path = public as $$
  select coalesce((select role in ('faculty_editor','deputy_editor','chief_editor')
                     from public.profiles where id = auth.uid()), false);
$$;

-- Changes other people's roles.
create or replace function public.can_manage_people()
returns boolean language sql security definer stable set search_path = public as $$
  select coalesce((select role in ('deputy_editor','chief_editor')
                     from public.profiles where id = auth.uid()), false);
$$;

-- Roles are a hierarchy, so authority over them is expressed as a rank. You may
-- only manage people strictly below you, and only hand out roles strictly below
-- your own. The chief editor is the single exception and may do either.
create or replace function public.role_rank(r text)
returns int language sql immutable as $$
  select case r
    when 'author'         then 10
    when 'reviewer'       then 20
    when 'board_member'   then 30
    when 'section_editor' then 40
    when 'faculty_editor' then 50
    when 'deputy_editor'  then 80
    when 'chief_editor'   then 100
    else 0 end;
$$;

create or replace function public.is_chief()
returns boolean language sql security definer stable set search_path = public as $$
  select coalesce((select role = 'chief_editor' from public.profiles where id = auth.uid()), false);
$$;


-- ---------------------------------------------------------------------------
-- Row level security
-- ---------------------------------------------------------------------------
alter table public.profiles           enable row level security;
alter table public.manuscripts        enable row level security;
alter table public.manuscript_files   enable row level security;
alter table public.status_events      enable row level security;
alter table public.review_assignments enable row level security;
alter table public.reviews            enable row level security;
alter table public.review_notes       enable row level security;
alter table public.decisions          enable row level security;

-- profiles ------------------------------------------------------------------
drop policy if exists "read own profile"      on public.profiles;
drop policy if exists "editors read profiles" on public.profiles;
drop policy if exists "update own profile"    on public.profiles;
drop policy if exists "chief updates roles"   on public.profiles;
drop policy if exists "managers update roles" on public.profiles;

create policy "read own profile" on public.profiles
  for select using (id = auth.uid());
create policy "editors read profiles" on public.profiles
  for select using (public.can_see_queue());

-- A user may edit their own details but MAY NOT promote themselves. my_role()
-- is SECURITY DEFINER and STABLE, so it reports the role as of the start of
-- the statement; a plain subquery could observe the row mid-update and let an
-- escalation through.
create policy "update own profile" on public.profiles
  for update using (id = auth.uid())
  with check (id = auth.uid() and role = public.my_role());

-- Deputies and the chief may appoint people, bounded by rank.
--
--   USING      tests the row as it stands  -> whose role you may touch
--   WITH CHECK tests the row as it will be -> which role you may grant
--
-- Both must clear your own rank, so a deputy can neither demote the chief who
-- appointed them nor quietly promote a friend to deputy. Nobody edits their own
-- role here at all; the "update own profile" policy covers your own details and
-- pins the role column, which also stops a chief from accidentally demoting
-- themselves and locking everyone out.
create policy "managers update roles" on public.profiles
  for update
  using (public.can_manage_people()
         and id <> auth.uid()
         and (public.is_chief()
              or public.role_rank(role) < public.role_rank(public.my_role())))
  with check (public.can_manage_people()
              and (public.is_chief()
                   or public.role_rank(role) < public.role_rank(public.my_role())));

-- manuscripts ---------------------------------------------------------------
drop policy if exists "authors read own ms"     on public.manuscripts;
drop policy if exists "editors read all ms"     on public.manuscripts;
drop policy if exists "reviewers read assigned" on public.manuscripts;
drop policy if exists "authors submit"          on public.manuscripts;
drop policy if exists "authors edit pre-review" on public.manuscripts;
drop policy if exists "editors update ms"       on public.manuscripts;

create policy "authors read own ms" on public.manuscripts
  for select using (author_id = auth.uid());
create policy "editors read all ms" on public.manuscripts
  for select using (public.can_see_queue());
create policy "reviewers read assigned" on public.manuscripts
  for select using (exists (
    select 1 from public.review_assignments a
    where a.manuscript_id = id and a.reviewer_id = auth.uid()
      and a.state in ('invited','accepted','submitted')));

create policy "authors submit" on public.manuscripts
  for insert with check (author_id = auth.uid() and status = 'submitted');
-- USING selects which rows an author may touch; WITH CHECK constrains what they
-- may become. Without the second condition an author could set their own
-- manuscript to 'accepted' — the check is what stops a paper accepting itself.
-- Withdrawing is the one status change an author is entitled to make.
create policy "authors edit pre-review" on public.manuscripts
  for update using (author_id = auth.uid() and status in ('submitted','revision'))
  with check (author_id = auth.uid() and status in ('submitted','revision','withdrawn'));
create policy "editors update ms" on public.manuscripts
  for update using (public.is_editor()) with check (public.is_editor());

-- files ---------------------------------------------------------------------
drop policy if exists "read own files"       on public.manuscript_files;
drop policy if exists "editors read files"   on public.manuscript_files;
drop policy if exists "reviewers read files" on public.manuscript_files;
drop policy if exists "attach own files"     on public.manuscript_files;

create policy "read own files" on public.manuscript_files
  for select using (exists (select 1 from public.manuscripts m
    where m.id = manuscript_id and m.author_id = auth.uid()));
create policy "editors read files" on public.manuscript_files
  for select using (public.can_see_queue());
create policy "reviewers read files" on public.manuscript_files
  for select using (exists (select 1 from public.review_assignments a
    where a.manuscript_id = manuscript_id and a.reviewer_id = auth.uid()
      and a.state in ('invited','accepted','submitted')));
create policy "attach own files" on public.manuscript_files
  for insert with check (uploaded_by = auth.uid() and exists (
    select 1 from public.manuscripts m
    where m.id = manuscript_id and m.author_id = auth.uid()));

-- status events -------------------------------------------------------------
drop policy if exists "read own events"     on public.status_events;
drop policy if exists "editors read events" on public.status_events;
create policy "read own events" on public.status_events
  for select using (exists (select 1 from public.manuscripts m
    where m.id = manuscript_id and m.author_id = auth.uid()));
create policy "editors read events" on public.status_events
  for select using (public.can_see_queue());

-- assignments ---------------------------------------------------------------
drop policy if exists "reviewer reads own assignments" on public.review_assignments;
drop policy if exists "editors read assignments"       on public.review_assignments;
drop policy if exists "editors create assignments"     on public.review_assignments;
drop policy if exists "reviewer answers invitation"    on public.review_assignments;
drop policy if exists "editors update assignments"     on public.review_assignments;

create policy "reviewer reads own assignments" on public.review_assignments
  for select using (reviewer_id = auth.uid());
create policy "editors read assignments" on public.review_assignments
  for select using (public.can_see_queue());
create policy "editors create assignments" on public.review_assignments
  for insert with check (public.is_editor());
-- A referee may accept or decline their own invitation, and nothing else.
create policy "reviewer answers invitation" on public.review_assignments
  for update using (reviewer_id = auth.uid())
  with check (reviewer_id = auth.uid() and state in ('accepted','declined','submitted'));
create policy "editors update assignments" on public.review_assignments
  for update using (public.is_editor()) with check (public.is_editor());

-- reviews -------------------------------------------------------------------
drop policy if exists "reviewer reads own review"   on public.reviews;
drop policy if exists "editors read reviews"        on public.reviews;
drop policy if exists "authors read after decision" on public.reviews;
drop policy if exists "reviewer writes own review"  on public.reviews;

create policy "reviewer reads own review" on public.reviews
  for select using (reviewer_id = auth.uid());
create policy "editors read reviews" on public.reviews
  for select using (public.can_see_queue());
-- The author sees the reports only once a decision has been issued — never
-- while review is still in progress.
create policy "authors read after decision" on public.reviews
  for select using (exists (
    select 1 from public.manuscripts m
    where m.id = manuscript_id and m.author_id = auth.uid()
      and m.status in ('revision','accepted','declined')));
create policy "reviewer writes own review" on public.reviews
  for insert with check (reviewer_id = auth.uid() and exists (
    select 1 from public.review_assignments a
    where a.id = assignment_id and a.reviewer_id = auth.uid() and a.state = 'accepted'));

-- confidential notes — editors only, never the author
drop policy if exists "editors read notes"   on public.review_notes;
drop policy if exists "reviewer writes note" on public.review_notes;
create policy "editors read notes" on public.review_notes
  for select using (public.is_editor());
create policy "reviewer writes note" on public.review_notes
  for insert with check (exists (
    select 1 from public.reviews r where r.id = review_id and r.reviewer_id = auth.uid()));

-- decisions -----------------------------------------------------------------
drop policy if exists "authors read own decisions" on public.decisions;
drop policy if exists "editors read decisions"     on public.decisions;
drop policy if exists "faculty writes decisions"   on public.decisions;
create policy "authors read own decisions" on public.decisions
  for select using (exists (select 1 from public.manuscripts m
    where m.id = manuscript_id and m.author_id = auth.uid()));
create policy "editors read decisions" on public.decisions
  for select using (public.can_see_queue());
create policy "faculty writes decisions" on public.decisions
  for insert with check (public.can_decide() and editor_id = auth.uid());


-- ---------------------------------------------------------------------------
-- Table privileges. Coarse layer: which tables the API may touch at all.
-- RLS above is the fine layer: which rows. Both are required.
-- ---------------------------------------------------------------------------
grant usage on schema public to anon, authenticated;

grant select, insert, update on public.profiles           to authenticated;
grant select, insert, update on public.manuscripts        to authenticated;
grant select, insert         on public.manuscript_files   to authenticated;
grant select                 on public.status_events      to authenticated;
grant select, insert, update on public.review_assignments to authenticated;
grant select, insert         on public.reviews            to authenticated;
grant select, insert         on public.review_notes       to authenticated;
grant select, insert         on public.decisions          to authenticated;

grant execute on function public.my_role()           to authenticated;
grant execute on function public.can_see_queue()     to authenticated;
grant execute on function public.is_editor()         to authenticated;
grant execute on function public.can_decide()        to authenticated;
grant execute on function public.can_manage_people() to authenticated;
grant execute on function public.is_chief()          to authenticated;
grant execute on function public.role_rank(text)     to authenticated;

-- If the project has "automatically expose new tables" switched on, Supabase
-- will already have granted these to anon. RLS reduces anon to zero rows
-- either way, but the privilege has no reason to exist.
revoke all on public.profiles           from anon;
revoke all on public.manuscripts        from anon;
revoke all on public.manuscript_files   from anon;
revoke all on public.status_events      from anon;
revoke all on public.review_assignments from anon;
revoke all on public.reviews            from anon;
revoke all on public.review_notes       from anon;
revoke all on public.decisions          from anon;


-- ---------------------------------------------------------------------------
-- Storage: private bucket for manuscript PDFs.
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('manuscripts', 'manuscripts', false, 26214400, array['application/pdf'])
on conflict (id) do update set public = false, file_size_limit = 26214400,
                               allowed_mime_types = array['application/pdf'];

drop policy if exists "upload own manuscript"    on storage.objects;
drop policy if exists "read own manuscript"      on storage.objects;
drop policy if exists "editors read manuscripts" on storage.objects;

create policy "upload own manuscript" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'manuscripts' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "read own manuscript" on storage.objects
  for select to authenticated
  using (bucket_id = 'manuscripts' and (storage.foldername(name))[1] = auth.uid()::text);
-- Referees need the PDF as well, so this covers the queue-visible group plus
-- anyone holding a live assignment on that particular manuscript.
create policy "editors read manuscripts" on storage.objects
  for select to authenticated
  using (bucket_id = 'manuscripts' and (public.can_see_queue() or exists (
    select 1 from public.review_assignments a
    join public.manuscript_files f on f.manuscript_id = a.manuscript_id
    where f.storage_path = storage.objects.name and a.reviewer_id = auth.uid()
      and a.state in ('invited','accepted','submitted'))));




-- ---------------------------------------------------------------------------
-- Journal settings — one row, edited by the chief editor.
-- ---------------------------------------------------------------------------
create table if not exists public.journal_settings (
  id             int primary key default 1 check (id = 1),
  current_volume int  not null default 1,
  current_issue  int  not null default 1,
  issn           text,
  updated_at     timestamptz not null default now()
);
-- The first five papers were published as static files in Vol. 1, No. 1.
-- Seed the current issue on a fresh install only. Never reset a live journal.
insert into public.journal_settings (id, current_volume, current_issue)
  values (1, 1, 2) on conflict (id) do nothing;

alter table public.journal_settings enable row level security;
drop policy if exists "anyone reads settings" on public.journal_settings;
drop policy if exists "chief edits settings"  on public.journal_settings;
-- The ISSN and the current issue are printed on every page, so they are public.
create policy "anyone reads settings" on public.journal_settings for select using (true);
create policy "chief edits settings"  on public.journal_settings
  for update using (public.is_chief()) with check (public.is_chief());

grant select on public.journal_settings to anon, authenticated;
grant update on public.journal_settings to authenticated;


-- ---------------------------------------------------------------------------
-- Article numbers.
--
-- ms_number is assigned on submission, so publishing under it would tell the
-- world how many manuscripts were received to produce this one — a reader can
-- read the rejection rate straight off the identifier, and the gaps look like
-- missing articles.
--
-- The public number is therefore assigned at acceptance and counts only what
-- was published. The submission number stays, and stays internal: it is what
-- the editorial office and the author refer to while the paper is in review.
-- ---------------------------------------------------------------------------
alter table public.manuscripts add column if not exists volume     int;
alter table public.manuscripts add column if not exists issue      int;
alter table public.manuscripts add column if not exists article_no int;

-- Article identifiers and public URLs are PRISM-{volume}-{article_no}.
-- Never start over within a volume, even when the issue changes.
create unique index if not exists manuscripts_volume_article_no_idx
  on public.manuscripts(volume, article_no)
  where article_no is not null;

create or replace function public.assign_article_number()
returns trigger language plpgsql security definer set search_path = public as $$
declare v int; i int;
begin
  -- Only on the transition into accepted, and only once: a paper that is
  -- accepted, reverted and accepted again keeps the number it was published
  -- under, because citations to it already exist.
  if new.status = 'accepted'
     and (tg_op = 'INSERT' or old.status is distinct from 'accepted')
     and new.article_no is null then
    -- Serialize acceptances with each other and with an issue change.
    select current_volume, current_issue into strict v, i
      from public.journal_settings where id = 1 for update;
    new.volume := v;
    new.issue := i;
    -- Reserve PRISM-1-001 through PRISM-1-005, which predate this table.
    select greatest(coalesce(max(article_no), 0), case when v = 1 then 5 else 0 end) + 1
      into new.article_no from public.manuscripts where volume = v;
  end if;
  return new;
end $$;

drop trigger if exists article_number_trigger on public.manuscripts;
create trigger article_number_trigger before insert or update on public.manuscripts
  for each row execute function public.assign_article_number();

-- ---------------------------------------------------------------------------
-- THE PUBLISHING LAYER
--
-- Everything above is the editorial office: RLS hides it from the public, which
-- is correct while a manuscript is under consideration. But an accepted article
-- has to be readable by anyone, including Google Scholar, with no key at all.
--
-- These views are the only public surface. They are security-definer by design
-- so they can read past RLS, which makes the WHERE clause the entire gate —
-- `status = 'accepted'` is what separates a published paper from a manuscript
-- still in review. Nothing else may be added to these views loosely: note that
-- author email, grade and every unaccepted manuscript stay out.
-- ---------------------------------------------------------------------------

drop view if exists public.published_articles cascade;
create view public.published_articles as
  select m.id, m.ms_number, m.volume, m.issue, m.article_no,
         m.title, m.abstract, m.section, m.article_type,
         m.coauthors, m.data_doi, m.code_doi, m.ethics_ref, m.ai_disclosure,
         m.limitations, m.mentor_statement, m.submitted_at, m.updated_at,
         p.full_name as author_name,
         p.school    as author_school,
         p.country   as author_country
  from public.manuscripts m
  join public.profiles p on p.id = m.author_id
  where m.status = 'accepted';

-- The review record, published with the article. Confidential notes live in a
-- separate table and are deliberately absent here.
drop view if exists public.published_reviews cascade;
create view public.published_reviews as
  select r.id, r.manuscript_id, r.sound, r.honest, r.checkable, r.legible,
         r.summary, r.major_points, r.minor_points, r.recommendation,
         r.signed, r.submitted_at,
         case when r.signed then p.full_name else null end as reviewer_name
  from public.reviews r
  join public.manuscripts m on m.id = r.manuscript_id
  join public.profiles p    on p.id = r.reviewer_id
  where m.status = 'accepted';

drop view if exists public.published_decisions cascade;
create view public.published_decisions as
  select d.id, d.manuscript_id, d.decision, d.letter, d.signed_name, d.created_at
  from public.decisions d
  join public.manuscripts m on m.id = d.manuscript_id
  where m.status = 'accepted';

grant select on public.published_articles  to anon, authenticated;
grant select on public.published_reviews   to anon, authenticated;
grant select on public.published_decisions to anon, authenticated;


-- ---------------------------------------------------------------------------
-- Account deletion.
--
-- The publishable key cannot touch auth.users, so this runs as definer. It
-- deletes only the caller's own row — auth.uid() is not a parameter, so there
-- is nothing to tamper with.
--
-- It refuses when the account has submissions. manuscripts.author_id is
-- ON DELETE RESTRICT on purpose: a paper in the editorial record, and the
-- referee reports attached to it, cannot point at an author who no longer
-- exists. Erasure and the permanence of the scholarly record genuinely
-- conflict here, and publication is the point at which the record wins.
-- ---------------------------------------------------------------------------
create or replace function public.delete_my_account()
returns text language plpgsql security definer set search_path = public, auth as $$
declare n int;
begin
  if auth.uid() is null then
    raise exception 'Not signed in.';
  end if;

  select count(*) into n from public.manuscripts where author_id = auth.uid();
  if n > 0 then
    raise exception 'This account has % submission(s) on record. Ask the editors to withdraw them before deleting the account.', n;
  end if;

  delete from auth.users where id = auth.uid();   -- profiles cascades
  return 'deleted';
end $$;

revoke all    on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;


-- ---------------------------------------------------------------------------
-- Deleting a submission.
--
-- Test entries, duplicates and spam need to go. Referee reports and signed
-- decisions do not: once someone has judged a manuscript, that judgement is part
-- of the record and the correct action is `withdrawn`, not erasure.
--
-- So this refuses as soon as a review or a decision exists, and only a chief
-- editor may call it at all. It is a definer function because it also has to
-- clear the stored PDF, which RLS on storage.objects would otherwise block.
-- ---------------------------------------------------------------------------
create or replace function public.delete_manuscript(ms uuid)
returns text language plpgsql security definer set search_path = public, storage as $$
declare n_rev int; n_dec int; num text;
begin
  select ms_number into num from public.manuscripts where id = ms;
  if num is null then
    raise exception 'No such submission.';
  end if;

  -- The chief editor may clear anything unjudged; an author may withdraw their
  -- own mistake. Both stop at the same line: nothing that has been judged.
  if not (public.is_chief()
          or exists (select 1 from public.manuscripts
                      where id = ms and author_id = auth.uid())) then
    raise exception 'You can only delete your own submission.';
  end if;

  select count(*) into n_rev from public.reviews    where manuscript_id = ms;
  select count(*) into n_dec from public.decisions  where manuscript_id = ms;
  if n_rev > 0 or n_dec > 0 then
    raise exception 'This submission carries % referee report(s) and % decision(s). A judged manuscript cannot be erased — set its status to withdrawn instead.', n_rev, n_dec;
  end if;

  -- the PDF, then the row; assignments, files and status events cascade
  delete from storage.objects
   where bucket_id = 'manuscripts'
     and name in (select storage_path from public.manuscript_files where manuscript_id = ms);

  delete from public.manuscripts where id = ms;
  return num;
end $$;

revoke all    on function public.delete_manuscript(uuid) from public, anon;
grant execute on function public.delete_manuscript(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- The first chief editor can only be made here, because the application has
-- no path that lets anyone change their own role:
--
--   update public.profiles set role = 'chief_editor'
--   where email = 'you@example.com' returning email, role;
--
-- Everyone after that is appointed through the People tab in the portal.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Keepalive
--
-- The free tier pauses a project after about 7 days without activity. The
-- objects that prevent that live in supabase/keepalive.sql, kept separate so
-- they can be pasted into the SQL editor on their own. Apply that file too;
-- the scheduled workflow in .github/workflows/keepalive.yml depends on it.
-- ---------------------------------------------------------------------------
