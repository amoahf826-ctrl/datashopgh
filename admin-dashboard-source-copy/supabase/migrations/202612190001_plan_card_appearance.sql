create table public.plan_card_appearances (
  scope text primary key,
  background_color text check (background_color is null or background_color ~ '^#[0-9A-Fa-f]{6}$'),
  image_url text,
  updated_at timestamptz not null default now(),
  check (scope ~ '^network:(MTN|AT|Telecel)$' or scope ~ '^subcategory:[0-9a-fA-F-]{36}$' or scope ~ '^bundle:[A-Za-z0-9_-]+$')
);

alter table public.plan_card_appearances enable row level security;
create policy "Read plan card appearances" on public.plan_card_appearances
  for select to anon, authenticated using (true);
create policy "Admins manage plan card appearances" on public.plan_card_appearances
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
grant select on public.plan_card_appearances to anon, authenticated;
grant insert, update, delete on public.plan_card_appearances to authenticated;
