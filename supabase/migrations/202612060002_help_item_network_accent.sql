-- Store the selected network accent used for each written guide or tutorial.
alter table public.public_help_items
  add column if not exists accent_network text not null default 'general';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.public_help_items'::regclass
      and conname = 'public_help_items_accent_network_check'
  ) then
    alter table public.public_help_items
      add constraint public_help_items_accent_network_check
      check (accent_network in ('general','mtn','tigo','telecel'));
  end if;
end;
$$;
