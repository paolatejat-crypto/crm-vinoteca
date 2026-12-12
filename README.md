# Vinoteca Lumbre · CRM (single source of truth for customers)

> Individual project "Build your own CRM". **The business and all data are invented**: no name, email or phone number belongs to a real person (emails use domains reserved for examples, `example.com/.net/.org`).

**Live site:** https://crm-vinoteca.vercel.app

## The business and the problem

Vinoteca Lumbre is a neighbourhood wine shop in Madrid that sells in its store, through its online shop, and runs a tasting every month. Each channel keeps its customers its own way: the website by email, the till by the e-receipt email (when the customer gives one) and the tastings by a mobile number written on a form, with no email. The shop thinks it has **1,363 customer records**, but they are **335 people**. It does not know that the person at Thursday's tasting is the same one who buys Albariño online, or how many of them it may legally contact. Without a single source of truth it cannot reward its best customers, cannot convert tasting guests who never bought, and spends discounts on people who would have bought anyway.

## The model in one picture

```
source_online_orders ─┐
source_store_tickets ─┼──<  contact_source_link  >──  contact  ──<  interaction
source_tasting_signups┘   (which row is which person     │  ▲
                           and by which rule)            │  └─ merged_into: a "dead" number points to the survivor
                                                         └──<  identity_review (possible matches a human decides)
segment: stores the RULE (JSON) of each audience, never the list
```

- **`contact`**: one row per person. Its `contact_id` is minted by the CRM and never changes. Email and mobile are how we *find* someone, not their key.
- **`interaction`**: everything each person did (online orders, in-store purchases, tastings), with a date.
- **Raw sources + link table**: the rows exactly as they arrived, uncleaned, and a record of which row became which person and by which rule. Any merge can be explained and undone.

Full detail: [docs/data-model.md](docs/data-model.md).

## The identity rule in five lines

1. **Same email** (trimmed, lowercase) → same person, merged automatically.
2. **No email, same mobile** (as +34XXXXXXXXX) → same person, merged automatically.
3. **Same mobile, different emails** → merged and flagged; the oldest customer number survives.
4. **Same name + same city, nothing else in common** → **not merged**; sent to a human review queue.
5. **Nothing matches** → a new person with their own number.

| Pass | Rule | Source rows |
|---|---|---:|
| 1 | Exact email | 577 |
| 2 | Exact mobile | 142 |
| 3 | Same mobile, different email (flagged merge) | 18 |
| 4 | Name + city → review | 5 |
| 5 | New person | 330 |
| 0 | Identical duplicate row | 15 |
| — | Unresolved (anonymous receipt, no data at all) | 276 |
| | **Total** | **1,363** |

**Checked against the truth.** The data generator records who is really who ([data/ground_truth.json](data/ground_truth.json)). Out of 313 real, identifiable people, the CRM creates 335 contacts. The gap is fully explained: +20 people who shop in store giving their email and come to tastings giving only their mobile (they share no data point, so they cannot be joined without guessing), +5 waiting in the review queue for a human, and −3 couples who share the family email and get wrongly merged by pass 1 (the CRM detects and shows them). All 12 people with two emails and one mobile are merged, and all 15 exact duplicates are caught.

## The six data-quality numbers (as of 6 Dec 2026, the last day with data)

| Number | Value | Out of |
|---|---:|---|
| Contacts with a usable email | 276 (82.4%) | 335 contacts |
| Contacts with consent (email or WhatsApp) | 183 (54.6%) | 335 contacts |
| Source rows joined to an existing person | 737 (54.1%) | 1,363 rows |
| Source rows left unresolved | 276 (20.2%) | 1,363 rows |
| Contacts with no interaction in 24 months | 41 (12.2%) | 335 contacts |
| Contacts reachable on no channel | 152 (45.4%) | 335 contacts |

**What the shop should do:** 137 people have a valid email but have never given permission to be contacted; 63 of them only buy in the physical store, where nobody asks. Asking for consent at the till (offering priority booking for tastings in return) is the cheapest way to grow the audience. And 20% of source rows are in-store sales with no owner: the shop needs to capture identity at the till.

## Activation

Four working segments (live count and CSV export) and one journey trigger specified with its control group: [docs/activation-plan.md](docs/activation-plan.md).

## What I would build next

1. "Same person / not the same" buttons on the review queue, which merge or dismiss and record who decided.
2. Undo a merge from the contact page (the data already allows it: `original_contact_id` in the link table).
3. A loyalty card at the till so receipts stop being anonymous.
4. A full consent history (every yes/no with its date) in its own table, instead of keeping only the latest answer.

## How it is built

Next.js (TypeScript, App Router) + Tailwind · Supabase (Postgres) · GitHub · Vercel.

- `supabase/schema.sql`: tables, normalisation, the 5 passes (`run_resolution()`), derived attributes (`contact_profile`), segments and quality.
- `data/*.csv`: the three invented sources. `scripts/generate_data.py` creates them with deliberate defects and saves the ground truth.
- `scripts/build_seed.py`: turns the CSVs into `supabase/seed.sql` and `supabase/setup_all.sql`.
- `scripts/check_resolution.py`: compares the resolution with the ground truth.
- `app/`: the screens (contacts, contact detail, segments, data quality, model).

To run it yourself: [docs/DEPLOY.md](docs/DEPLOY.md).

## Use of AI

Built with Claude (Anthropic) as a coding assistant: code, SQL, data generation and first drafts of the documentation. What went wrong and how it was fixed is in [docs/ai-log.md](docs/ai-log.md).
