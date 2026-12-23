alter table public.bundle_subcategories
  add column if not exists image_url text;

insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values (
  'public-subcategory-images',
  'public-subcategory-images',
  true,
  3145728,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update
set public = true,
    file_size_limit = 3145728,
    allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

drop policy if exists "Read public subcategory images" on storage.objects;
create policy "Read public subcategory images" on storage.objects
  for select to anon, authenticated
  using (bucket_id = 'public-subcategory-images');

drop policy if exists "Admins upload public subcategory images" on storage.objects;
create policy "Admins upload public subcategory images" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'public-subcategory-images' and public.is_admin());

drop policy if exists "Admins update public subcategory images" on storage.objects;
create policy "Admins update public subcategory images" on storage.objects
  for update to authenticated
  using (bucket_id = 'public-subcategory-images' and public.is_admin())
  with check (bucket_id = 'public-subcategory-images' and public.is_admin());

drop policy if exists "Admins delete public subcategory images" on storage.objects;
create policy "Admins delete public subcategory images" on storage.objects
  for delete to authenticated
  using (bucket_id = 'public-subcategory-images' and public.is_admin());
