# Data model · Vinoteca Lumbre

## What a customer is here

A **person** who buys wine (in store or online) or who has come to a tasting. Customers and prospects live in the same table, told apart by their stage (`lifecycle_stage`), not by being kept in different tables. We do not model households or companies: the shop sells to individuals.

## Entities

| Table | One row is | Key | Important fields |
|---|---|---|---|
| `contact` | one person, customer or prospect | `contact_id` (minted by the CRM) | email_norm, phone_norm, display_name, name_norm, city, consent_email (+date, source), consent_whatsapp (+date, source), merged_into |
| `interaction` | something a person did, with a date | `interaction_id` | contact_id, occurred_at, type, is_purchase, amount_eur, channel, detail, wine_style, source_name, source_row_id |
| `source_online_orders` | one web order, as it arrived | `raw_id` | order_id, customer_name, email, phone, ordered_at (yyyy-mm-dd), product, wine_style, amount_eur, shipping_city, newsletter_optin |
| `source_store_tickets` | one till receipt, as it arrived | `raw_id` | ticket_id, sold_at (dd/mm/yyyy), customer_email (only if they asked for an e-receipt), product, wine_style, amount_eur |
| `source_tasting_signups` | one tasting signup, as it arrived | `raw_id` | signup_id, full_name, mobile, city, tasting, signed_up_on (dd/mm/yyyy), whatsapp_ok — **no email** |
| `contact_source_link` | one source row resolved (or not) into a person | `link_id`; unique (source_name, source_row_id) | contact_id, match_method, match_pass, match_score, flagged, original_contact_id |
| `identity_review` | a weak possible match that a human decides | `review_id` | new_contact_id, candidate_contact_id, reason, status |
| `segment` | an audience saved as a rule | `segment_id` | name, description, definition (JSON) |

Each source arrives with its own identifier (`order_id`, `ticket_id`, `signup_id`) and its own idea of who somebody is: the website by email, the till by email *sometimes*, the tastings by mobile. We also keep `raw_id` because a source can repeat its own id (duplicate rows).

**Business layer** (what a wine shop needs and a padel club does not): `wine_style` on every purchase to compute the **preferred style**, the name of the **tasting** attended, and **WhatsApp** consent, the channel the shop uses to announce tastings.

## Relationships and cardinality

- One person has **many** interactions; each interaction belongs to **exactly one** person.
- One person has **many** source links; each source row resolves to **at most one** person (or none: `unresolved`).
- Source tables **never** point at a person directly, only through `contact_source_link`, because joining is a decision and decisions get recorded.
- A merged person is not deleted: `merged_into` points to the survivor. Anything that uses the old number still works (on the site, `/contacts/<old number>` leads to the survivor). Every list filters `merged_into is null`.
- A segment does not point at people: it stores a rule that runs every time.

## Normalisation (on the way into the golden record; the source is never touched)

| Field | What is done | If it cannot be read |
|---|---|---|
| Email | trim, lowercase. Gmail dots and "+tags" are **not** stripped (that would be guessing) | NULL (e.g. `maria.lopez@`) |
| Mobile | strip every non-digit, accept a 34 / 0034 prefix, require 9 digits starting with 6 or 7 → `+34XXXXXXXXX` | NULL |
| Name | lowercase, accents removed, spaces collapsed; for comparison only (the original is displayed) | NULL if it contains digits (a phone typed into the name field) |
| Date | accepts `dd/mm/yyyy` or `yyyy-mm-dd` and checks the date exists | NULL |

Values left NULL after normalisation (these are findings, not errors):

| Source | Rows | Email NULL | …of which typed but unreadable | Mobile NULL | Name NULL | Date NULL |
|---|---:|---:|---:|---:|---:|---:|
| Online orders | 627 | 15 | 4 | 0 | 0 | 0 |
| Store receipts | 541 | 271 | 0 | — | — | 0 |
| Tastings | 195 | — | — | 14 | 8 | 0 |

The 271 receipts without an email are anonymous purchases: half of the till cannot be attributed to anyone. The 8 NULL names are phone numbers typed into the name field: we do not "rescue" them by moving them to the mobile field, because that would be guessing.

## The identity rule

It runs in passes, strongest signal first. A row resolved in one pass is never reconsidered. Every decision writes its row in `contact_source_link` with its rule and confidence. It is idempotent: it only processes rows without a link, so running it again creates no duplicates.

| Pass | Rule | Confidence | Action | Rows |
|---|---|---|---|---:|
| 0 | Row identical to an earlier row from the same source | — | same person, creates no interaction | 15 |
| 1 | Same normalised email | high (1.0) | merged automatically | 577 |
| 2 | No email, same normalised mobile | high (1.0) | merged automatically | 142 |
| 3 | Same mobile, different emails | medium (0.8) | merged, flagged ⚑, oldest number survives | 18 |
| 4 | Same normalised name + same city, nothing else in common | low (0.5) | **not merged**: new person + review queue | 5 |
| 5 | Nothing matches | — | new person | 330 |
| — | No identifier at all | — | unresolved | 276 |

"Of 1,363 source rows, 577 resolved on email, 142 on mobile, 18 were merged and flagged for sharing a mobile, 5 are queued for review, 330 are new people, 15 were exact duplicates and 276 cannot be attributed to anyone."

**What the rule refuses to do:** merge on names. A city has more than one "María García"; an automatic merge on name mixes up the purchases and the consents of two different people, and that is very hard to undo. That is why pass 4 only proposes.

**Its known limit:** two people using the same family email are merged in pass 1 (it happens 3 times in the data). The CRM detects it (same email, different first names) and shows it under Data quality.

## Derived attributes (view `contact_profile`, never typed in by hand)

Purchases, total value, first and last purchase, recency in days, purchases in the last 12 months, tastings, preferred style (the most bought), value decile and stage:

| Stage | Rule |
|---|---|
| prospect | 0 purchases (came to a tasting) |
| customer | 1 purchase, the latest ≤ 270 days ago |
| repeat | 2+ purchases, the latest ≤ 270 days ago |
| lapsed | latest purchase > 270 days ago |

The reference date is the last day with activity in the data (6 Dec 2026), so the numbers are reproducible.

## Consent and reachability

- Email: the latest answer to the newsletter box on the website wins (stored with its date and source order). Giving an email at the till for a receipt is **not** marketing consent.
- WhatsApp: the latest answer on the tasting form wins.
- Reachable on a channel = valid contact data **and** consent on that channel. This rule is fixed at the bottom of every segment query: no box in the interface can bypass it.
