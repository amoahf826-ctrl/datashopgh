alter table public.platform_settings drop constraint if exists platform_settings_key_check;
alter table public.platform_settings add constraint platform_settings_key_check
  check (key in (
    'storefront_maintenance','agent_dashboard_maintenance','storefront_live_sales',
    'wallet_deposits_enabled','active_bundle_provider','number_verification_provider',
    'storefront_contact','paystack_fee_recovery','agent_cashout_policy',
    'result_checker_pricing','storefront_service_card_images'
  ));

insert into public.platform_settings(key, value)
values ('storefront_service_card_images', '{"airtime":"","result_checker":""}'::jsonb)
on conflict (key) do nothing;

drop policy if exists "Public read storefront state" on public.platform_settings;
create policy "Public read storefront state" on public.platform_settings for select
  using (key in (
    'storefront_maintenance','storefront_live_sales','wallet_deposits_enabled',
    'active_bundle_provider','number_verification_provider','storefront_contact',
    'paystack_fee_recovery','storefront_service_card_images'
  ));

insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values (
  'public-storefront-service-images',
  'public-storefront-service-images',
  true,
  3145728,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update
set public = true,
    file_size_limit = 3145728,
    allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

drop policy if exists "Read storefront service card images" on storage.objects;
create policy "Read storefront service card images" on storage.objects
  for select to anon, authenticated
  using (bucket_id = 'public-storefront-service-images');

drop policy if exists "Admins upload storefront service card images" on storage.objects;
create policy "Admins upload storefront service card images" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'public-storefront-service-images' and public.is_admin());

drop policy if exists "Admins update storefront service card images" on storage.objects;
create policy "Admins update storefront service card images" on storage.objects
  for update to authenticated
  using (bucket_id = 'public-storefront-service-images' and public.is_admin())
  with check (bucket_id = 'public-storefront-service-images' and public.is_admin());

drop policy if exists "Admins delete storefront service card images" on storage.objects;
create policy "Admins delete storefront service card images" on storage.objects
  for delete to authenticated
  using (bucket_id = 'public-storefront-service-images' and public.is_admin());
