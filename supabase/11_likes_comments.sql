-- Jimothy's D10 Isekai JRPG: likes and comments on OurSpace blog entries, plus notifications
-- Run once in the Supabase SQL Editor, after 10_bigger_songs.sql. Safe to run more than once.
-- Anyone logged in who can read an entry can like it and comment on it. Comments can be written as yourself
-- or as one of your characters. You can edit or delete your own comments, and an entry's author can delete
-- any comment on their entry. Likes and comments send the other person a notification.

-- COMMENTS ------------------------------------------------------------------------------------------
create table if not exists public.post_comments (
  id           uuid primary key default gen_random_uuid(),
  post_id      uuid not null references public.posts (id) on delete cascade,
  author       uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  character_id uuid references public.characters (id) on delete set null,
  body         text not null check (char_length(body) between 1 and 2000),
  created_at   timestamptz not null default now(),
  edited_at    timestamptz
);
create index if not exists post_comments_post_idx on public.post_comments (post_id, created_at);
alter table public.post_comments enable row level security;

-- (a post you can't read hides its comments too: the posts table's own rules apply inside these checks)
drop policy if exists "read comments on posts you can see" on public.post_comments;
create policy "read comments on posts you can see"
  on public.post_comments for select to anon, authenticated
  using (exists (select 1 from public.posts p where p.id = post_id));
drop policy if exists "comment on posts you can see" on public.post_comments;
create policy "comment on posts you can see"
  on public.post_comments for insert to authenticated
  with check (author = (select auth.uid())
              and exists (select 1 from public.posts p where p.id = post_id)
              and (character_id is null or exists (select 1 from public.characters c where c.id = character_id and c.owner = (select auth.uid()))));
drop policy if exists "edit your own comments" on public.post_comments;
create policy "edit your own comments"
  on public.post_comments for update to authenticated
  using (author = (select auth.uid()))
  with check (author = (select auth.uid()));
drop policy if exists "delete your comments or comments on your posts" on public.post_comments;
create policy "delete your comments or comments on your posts"
  on public.post_comments for delete to authenticated
  using (author = (select auth.uid())
         or exists (select 1 from public.posts p where p.id = post_id and p.author = (select auth.uid()))
         or (select public.is_admin()));
grant select on public.post_comments to anon;
grant select, insert, update, delete on public.post_comments to authenticated;

-- only the words can change, and a change marks the comment as edited
create or replace function public.comments_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.id := old.id; new.post_id := old.post_id; new.author := old.author; new.character_id := old.character_id; new.created_at := old.created_at;
  if new.body is distinct from old.body then new.edited_at := now(); else new.edited_at := old.edited_at; end if;
  return new;
end; $$;
drop trigger if exists comments_guard on public.post_comments;
create trigger comments_guard before update on public.post_comments for each row execute function public.comments_guard();

-- LIKES ---------------------------------------------------------------------------------------------
create table if not exists public.post_likes (
  post_id    uuid not null references public.posts (id) on delete cascade,
  player     uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, player)
);
create table if not exists public.comment_likes (
  comment_id uuid not null references public.post_comments (id) on delete cascade,
  player     uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, player)
);
alter table public.post_likes enable row level security;
alter table public.comment_likes enable row level security;

drop policy if exists "see likes on posts you can see" on public.post_likes;
create policy "see likes on posts you can see" on public.post_likes for select to anon, authenticated
  using (exists (select 1 from public.posts p where p.id = post_id));
drop policy if exists "like posts you can see" on public.post_likes;
create policy "like posts you can see" on public.post_likes for insert to authenticated
  with check (player = (select auth.uid()) and exists (select 1 from public.posts p where p.id = post_id));
drop policy if exists "take back your like" on public.post_likes;
create policy "take back your like" on public.post_likes for delete to authenticated
  using (player = (select auth.uid()));

drop policy if exists "see likes on comments you can see" on public.comment_likes;
create policy "see likes on comments you can see" on public.comment_likes for select to anon, authenticated
  using (exists (select 1 from public.post_comments c where c.id = comment_id));
drop policy if exists "like comments you can see" on public.comment_likes;
create policy "like comments you can see" on public.comment_likes for insert to authenticated
  with check (player = (select auth.uid()) and exists (select 1 from public.post_comments c where c.id = comment_id));
drop policy if exists "take back your comment like" on public.comment_likes;
create policy "take back your comment like" on public.comment_likes for delete to authenticated
  using (player = (select auth.uid()));
grant select on public.post_likes, public.comment_likes to anon;
grant select, insert, delete on public.post_likes, public.comment_likes to authenticated;

-- NOTIFICATIONS -------------------------------------------------------------------------------------
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  recipient  uuid not null references public.profiles (id) on delete cascade,
  actor      uuid references public.profiles (id) on delete cascade,
  kind       text not null check (kind in ('post_like', 'comment', 'comment_like')),
  post_id    uuid references public.posts (id) on delete cascade,
  comment_id uuid references public.post_comments (id) on delete cascade,
  created_at timestamptz not null default now(),
  seen       boolean not null default false
);
create index if not exists notifications_recipient_idx on public.notifications (recipient, created_at desc);
alter table public.notifications enable row level security;
drop policy if exists "see your notifications" on public.notifications;
create policy "see your notifications" on public.notifications for select to authenticated using (recipient = (select auth.uid()));
drop policy if exists "mark your notifications seen" on public.notifications;
create policy "mark your notifications seen" on public.notifications for update to authenticated
  using (recipient = (select auth.uid())) with check (recipient = (select auth.uid()));
drop policy if exists "clear your notifications" on public.notifications;
create policy "clear your notifications" on public.notifications for delete to authenticated using (recipient = (select auth.uid()));
grant select, update, delete on public.notifications to authenticated;

-- the database writes notifications itself (players can't make fake ones); never for your own posts or comments
create or replace function public.notify_activity()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r uuid; pid uuid;
begin
  if tg_table_name = 'post_likes' then
    select author into r from public.posts where id = new.post_id;
    if r is not null and r <> new.player then
      insert into public.notifications (recipient, actor, kind, post_id) values (r, new.player, 'post_like', new.post_id);
    end if;
  elsif tg_table_name = 'post_comments' then
    select author into r from public.posts where id = new.post_id;
    if r is not null and r <> new.author then
      insert into public.notifications (recipient, actor, kind, post_id, comment_id) values (r, new.author, 'comment', new.post_id, new.id);
    end if;
  elsif tg_table_name = 'comment_likes' then
    select author, post_id into r, pid from public.post_comments where id = new.comment_id;
    if r is not null and r <> new.player then
      insert into public.notifications (recipient, actor, kind, post_id, comment_id) values (r, new.player, 'comment_like', pid, new.comment_id);
    end if;
  end if;
  return new;
end; $$;
revoke all on function public.notify_activity() from public, anon, authenticated;

-- taking back a like takes back its notification
create or replace function public.unnotify_like()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'post_likes' then
    delete from public.notifications where kind = 'post_like' and post_id = old.post_id and actor = old.player;
  else
    delete from public.notifications where kind = 'comment_like' and comment_id = old.comment_id and actor = old.player;
  end if;
  return old;
end; $$;
revoke all on function public.unnotify_like() from public, anon, authenticated;

drop trigger if exists post_likes_notify on public.post_likes;
create trigger post_likes_notify after insert on public.post_likes for each row execute function public.notify_activity();
drop trigger if exists comment_likes_notify on public.comment_likes;
create trigger comment_likes_notify after insert on public.comment_likes for each row execute function public.notify_activity();
drop trigger if exists post_comments_notify on public.post_comments;
create trigger post_comments_notify after insert on public.post_comments for each row execute function public.notify_activity();
drop trigger if exists post_likes_unnotify on public.post_likes;
create trigger post_likes_unnotify after delete on public.post_likes for each row execute function public.unnotify_like();
drop trigger if exists comment_likes_unnotify on public.comment_likes;
create trigger comment_likes_unnotify after delete on public.comment_likes for each row execute function public.unnotify_like();
