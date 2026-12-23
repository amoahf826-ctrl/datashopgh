# CheapDataBundle Admin Dashboard source copy

This is a local source-code snapshot of the Admin Dashboard and the supporting application, database migrations, and server functions as they existed when this copy was made.

## What's included

- `src/` — Admin Dashboard layout, styles, settings screens, shared UI, and application wiring.
- `supabase/` — database schema migrations and Edge Functions used by the application, including admin settings and business operations.
- `public/` — public UI assets and logos.
- `scripts/` — project helper scripts.
- Root app/build configuration and `package.json` / lockfile.

## Use

From this directory, install dependencies with `npm install`, then run the scripts listed in `package.json` (for example `npm run dev`). The dashboard is part of the application; it is not a standalone admin app.

## Live data and credentials

This copy does not connect to or modify the live site by itself. No `.env.local`, `.env.admin.local`, service-role key, API secret, signing key, or live database records are included. `.env.example` only lists the expected variable names. Dynamic settings such as current plan prices, enabled categories, and account-specific overrides are stored in the connected production database; the source and migrations are included here, but the live values are not copied into this package.
