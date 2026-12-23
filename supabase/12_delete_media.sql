-- Jimothy's D10 Isekai JRPG: deleting OurSpace uploads
-- Run once in the Supabase SQL Editor, after 11_likes_comments.sql. Safe to run more than once.
-- Players could already delete their own files. This lets the Storyteller delete anyone's pictures and songs,
-- and tidies up every page and blog entry that was still pointing at a file that has been deleted.

drop policy if exists "the Storyteller can delete any picture or song" on storage.objects;
create policy "the Storyteller can delete any picture or song"
  on storage.objects for delete
  to authenticated
  using (bucket_id in ('ourspace', 'ourspace-music') and (select public.is_admin()));

-- Call after deleting a file. It only does anything when the file is really gone, so it can't be used
-- to strip a picture or song that still exists.
create or replace function public.clear_deleted_media(u text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m text[];
begin
  m := regexp_match(u, '^https://[^/]+/storage/v1/object/public/(ourspace|ourspace-music)/([0-9a-f-]{36}/[A-Za-z0-9._-]+)$');
  if m is null then raise exception 'That is not an OurSpace upload.' using errcode = 'P0001'; end if;
  if exists (select 1 from storage.objects o where o.bucket_id = m[1] and o.name = m[2]) then
    raise exception 'That upload could not be deleted. Only its owner or the Storyteller can delete it.' using errcode = 'P0001';
  end if;
  if m[1] = 'ourspace' then
    update public.posts set images = images - u where images ? u;
    update public.player_pages set pic_url = '' where pic_url = u;
    update public.character_pages set pic_url = '' where pic_url = u;
    update public.player_pages set theme = theme - 'bgImage' where theme #>> '{bgImage,url}' = u;
    update public.character_pages set theme = theme - 'bgImage' where theme #>> '{bgImage,url}' = u;
  else
    update public.player_pages set theme = theme - 'song' where theme #>> '{song,url}' = u;
    update public.character_pages set theme = theme - 'song' where theme #>> '{song,url}' = u;
  end if;
end;
$$;
revoke all on function public.clear_deleted_media(text) from public, anon;
grant execute on function public.clear_deleted_media(text) to authenticated;
