# Deploy it yourself

Everything is on free tiers; no credit card.

1. **Supabase**: create a project. In **SQL Editor → New query**, paste all of `supabase/setup_all.sql` and click **Run**. It creates the tables, loads the three sources and runs identity resolution (577 / 142 / 18 / 5 / 330 / 15 / 276). It is safe to run again: it drops and rebuilds everything, with the same customer numbers.
2. Copy the **Project URL** (Project Settings → Data API, or the Connect button) and the **secret key** (Project Settings → API Keys, `sb_secret_…`; on older projects the legacy `service_role` key).
3. **Vercel**: Add New → Project → import this repository. Add two environment variables, `SUPABASE_URL` and `SUPABASE_SECRET_KEY`, then Deploy. If you change a variable later, redeploy.

Locally: put the same two variables in `.env.local` (never committed), then `npm install` and `npm run dev`.

The secret key is only used in server code; nothing named `NEXT_PUBLIC_` is used, so no key reaches the browser. RLS is on with no policies, and the public key is revoked from every table, view and function.

| You see | It is almost always |
|---|---|
| Error page on Vercel | Variables missing, or added without a redeploy |
| "permission denied" | You used the publishable/anon key instead of the secret key |
| Empty tables | `setup_all.sql` did not run in full: paste all of it again and Run |

To regenerate the data: `python3 scripts/generate_data.py && python3 scripts/build_seed.py`. To check the resolution against the ground truth: `DATABASE_URL=... python3 scripts/check_resolution.py`.
