# AI log

**Tool:** Claude (Anthropic), as a coding assistant for the whole project: data generator, SQL, Next.js screens and first drafts of the documentation (including translating the site and documents from Spanish to English).

## What I asked for and got straight away

I asked for the full CRM for a wine shop with three sources (website, till and tastings), following the shape of the padel club in the brief. Passes 1 to 3 of identity resolution matched the generator's ground truth first time: all 12 people with two emails and one mobile were merged, and all 15 exact duplicates were caught. The contacts, contact detail and segment screens compiled and worked first time.

## What it got confidently wrong, and how it was caught

**The review queue (pass 4) came up short.** The first version compared each "name + city only" row with the people who *already existed* when pass 4 ran. But someone who only comes to tastings appears twice in the same file: once with a mobile and once without. The row with the mobile was not a contact yet (it is created in pass 5), so the row without it ended up as a new person that nobody reviewed. The code looked right and gave plausible numbers (3 in review). It was caught by comparing the resolution with the generator's ground truth (`scripts/check_resolution.py`): real person no. 72 was split across **three** contacts and none of them was in the review queue. The fix was a second pass-4 check after pass 5. Now there are 5 in review, and all 5 really are the same person.

**Other mistakes caught before publishing:**
- It removed accents with the `unaccent` extension, called as `public.unaccent`. In Supabase, extensions are installed in another schema (`extensions`), so it would have failed exactly at deployment. It was replaced by a self-contained function.
- It turned on row-level security (RLS) on every table and took the protection for granted. But Postgres *views* do not respect RLS, and Supabase grants read access to the public key by default: anyone with that key could have read the whole `contact_profile` view. An explicit `revoke` was added, and the public key was checked to get "permission denied".
- The Next.js 16 starter enables a new cache ("Cache Components") by default, which changes how pages that read data must be written. For a CRM, where every visit must show the data as it is at that moment, it was switched off and every page is marked as dynamic.

## What was decided or fixed by hand

- A name **never** merges on its own (pass 4 = review, not merge).
- Giving an email at the till for a receipt is **not** marketing consent.
- A phone typed into the name field stays NULL instead of being "rescued".
- The reference date is the last day with data, not "today", so the numbers in the README do not drift by themselves.
- Shared family emails (3 couples wrongly merged in pass 1) are detected and shown rather than hidden.

## One thing I now understand that I did not before

What surprised me most is that the shop thought it had 1,363 customers and they are really only 335 people, that it can legally contact only 183 of them, and that there are 276 records (almost all in-store purchases) it cannot attribute to anyone. I now understand that without bringing the data together a business does not really know its customers.
