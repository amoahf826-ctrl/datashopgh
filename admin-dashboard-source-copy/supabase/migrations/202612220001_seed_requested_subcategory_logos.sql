-- Set the requested storefront logos on the matching existing subcategories.
-- Admins can replace or remove each picture in Categories after this migration.
update public.bundle_subcategories s
set image_url = case
  when c.network = 'AT' and regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g') like '%bigtime%'
    then '/logos/tigo-big-time.png'
  when c.network = 'AT' and regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g') like '%ishare%'
    then '/logos/at-ishare.png'
  when c.network = 'MTN' and regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g') in ('mtnexpress', 'mtnxpress')
    then '/logos/mtn-express.png'
  when c.network = 'MTN' and regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g') in ('mtn', 'mtndata', 'mtnstandard')
    then '/logos/mtn-bundle.png'
  else s.image_url
end
from public.bundle_categories c
where c.id = s.category_id and (
  (c.network = 'AT' and regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g') ~ '(bigtime|ishare)')
  or (c.network = 'MTN' and regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g') in
    ('mtn', 'mtndata', 'mtnstandard', 'mtnexpress', 'mtnxpress'))
);
