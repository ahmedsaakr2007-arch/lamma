-- Run only at cutover, after every client can send encrypted messages.
-- Refuses plain text, sticker and media rows from now on. Games are unaffected.
create or replace function public.require_encrypted() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.kind in ('text','sticker','image','video','voice','file') and not new.deleted_for_all
     and coalesce(new.body, '') <> '' and new.body not like 'e2e1:%' then
    raise exception 'messages must be end-to-end encrypted';
  end if;
  return new;
end $$;
drop trigger if exists messages_require_encrypted on public.messages;
create trigger messages_require_encrypted before insert or update on public.messages
for each row execute function public.require_encrypted();
