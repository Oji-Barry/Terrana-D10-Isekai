-- Jimothy's D10 Isekai JRPG: deleting OurSpace uploads (pictures and songs)
-- Run once in the Supabase SQL Editor, after 11_likes_comments.sql. Safe to run more than once.
-- Players could already delete their own files (03_ourspace_pictures.sql and 07_music.sql). This adds:
--   1. The admin (the moderator) can delete anyone's picture or song.
--   2. forget_upload: after a file is deleted, takes it off every page that used it
--      (profile pictures, backgrounds, profile songs, and blog entry pictures), so nothing points at a missing file.

-- 1. MODERATOR DELETE -------------------------------------------------------------------------------
drop policy if exists "admin deletes any ourspace picture" on storage.objects;
create policy "admin deletes any ourspace picture"
  on storage.objects for delete
  to authenticated
  using (bucket_id = 'ourspace' and (select public.is_admin()));

drop policy if exists "admin deletes any profile song" on storage.objects;
create policy "admin deletes any profile song"
  on storage.objects for delete
  to authenticated
  using (bucket_id = 'ourspace-music' and (select public.is_admin()));

-- 2. CLEAN UP AFTER A DELETE -----------------------------------------------------------------------
-- Only the file's owner or the admin can run it, and only once the file is really gone,
-- so it can't be used to strip a picture that still exists off someone's page.
-- Returns how many pages and blog entries it changed.
create or replace function public.forget_upload(bucket text, path text)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  tail text;
  n int := 0;
  k int;
begin
  if bucket not in ('ourspace', 'ourspace-music') then
    raise exception 'Not an OurSpace upload.' using errcode = 'P0001';
  end if;
  if path is null or path = '' or position('..' in path) > 0 then
    raise exception 'Bad file name.' using errcode = 'P0001';
  end if;
  if split_part(path, '/', 1) <> (select auth.uid())::text and not (select public.is_admin()) then
    raise exception 'You can only delete your own uploads.' using errcode = '42501';
  end if;
  if exists (select 1 from storage.objects o where o.bucket_id = bucket and o.name = path) then
    raise exception 'Delete the file first.' using errcode = 'P0001';
  end if;

  -- every link to the file ends like this, whatever the site's address is
  tail := '/storage/v1/object/public/' || bucket || '/' || path;

  -- profile pictures
  update public.player_pages set pic_url = '' where right(pic_url, length(tail)) = tail;
  get diagnostics k = row_count; n := n + k;
  update public.character_pages set pic_url = '' where right(pic_url, length(tail)) = tail;
  get diagnostics k = row_count; n := n + k;

  -- background pictures
  update public.player_pages set theme = theme - 'bgImage' where right(coalesce(theme -> 'bgImage' ->> 'url', ''), length(tail)) = tail;
  get diagnostics k = row_count; n := n + k;
  update public.character_pages set theme = theme - 'bgImage' where right(coalesce(theme -> 'bgImage' ->> 'url', ''), length(tail)) = tail;
  get diagnostics k = row_count; n := n + k;

  -- profile songs (other players may have picked this song for their own page)
  update public.player_pages set theme = theme - 'song' where right(coalesce(theme -> 'song' ->> 'url', ''), length(tail)) = tail;
  get diagnostics k = row_count; n := n + k;
  update public.character_pages set theme = theme - 'song' where right(coalesce(theme -> 'song' ->> 'url', ''), length(tail)) = tail;
  get diagnostics k = row_count; n := n + k;

  -- blog entry pictures (the entry itself stays, minus that picture)
  update public.posts p
     set images = coalesce((select jsonb_agg(e order by i)
                              from jsonb_array_elements(p.images) with ordinality as x(e, i)
                             where right(coalesce(e #>> '{}', ''), length(tail)) <> tail), '[]'::jsonb)
   where exists (select 1 from jsonb_array_elements(p.images) e where right(coalesce(e #>> '{}', ''), length(tail)) = tail);
  get diagnostics k = row_count; n := n + k;

  return n;
end;
$$;
revoke all on function public.forget_upload(text, text) from public, anon;
grant execute on function public.forget_upload(text, text) to authenticated;
