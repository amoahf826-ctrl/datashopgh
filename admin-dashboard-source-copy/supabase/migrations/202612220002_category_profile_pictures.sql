alter table public.bundle_categories add column if not exists image_url text;

-- The folder cards use the parent picture for MTN and the child picture for
-- iShare, MTN Express and Big Time. Keep those child pictures independently editable.
update public.bundle_categories
set image_url = '/logos/mtn-bundle.png'
where network = 'MTN'
  and regexp_replace(lower(name), '[^a-z0-9]', '', 'g') in ('mtndata', 'mtn');
