# Activation plan · Vinoteca Lumbre

A CRM nobody activates is a filing cabinet. These segments are **working on the site** (Segments screen), with a live count and CSV export. Numbers are as of 6 Dec 2026, the last day with data; reopening a segment recomputes it.

**Every** segment carries a fixed rule that cannot be switched off: only people with valid contact data on the channel **and** consent on that channel get in.

## Segment 1 · Second purchase (onboarding) · 10 people

| | |
|---|---|
| Condition in the data | Exactly 1 purchase, made 30 to 90 days ago; email with consent |
| Saved rule | `{"channel":"email","max_purchases":1,"min_days_since_first":30,"max_days_since_first":90}` |
| What we do | Email with a recommendation in their own style (the CRM knows their preferred style) and an invitation to the next tasting |
| Why | The second purchase is where the relationship starts. No discount: a recommendation, not a price cut |

## Segment 2 · Reactivation of lapsed customers with consent · 70 people

| | |
|---|---|
| Condition in the data | No purchase in more than 9 months (stage *lapsed*); email with consent |
| Saved rule | `{"channel":"email","lifecycle":["lapsed"]}` |
| What we do | Two emails two weeks apart ("We miss you" + news in their style) |
| Stop | Ends on purchase or after the second email |
| Suppression | Anyone who opens neither email is removed from email campaigns for 6 months: writing to people who don't read hurts deliverability for everyone else |

## Segment 3 · Tasting guests who never bought · 32 people

| | |
|---|---|
| Condition in the data | Stage *prospect* (0 purchases); WhatsApp with consent |
| Saved rule | `{"channel":"whatsapp","lifecycle":["prospect"]}` |
| What we do | Conversion message. This is **the only audience where a discount is justified**: they are not customers yet |

## Segment 4 · Top 10%: early access · 17 people

| | |
|---|---|
| Condition in the data | Top decile by total spend; email with consent |
| Saved rule | `{"channel":"email","top_value_decile":true}` |
| What we do | No discount. Priority booking for tastings and limited vintages: it costs nothing and protects margin |

## Journey trigger · "After the tasting"

| | |
|---|---|
| **Event that starts it** | A tasting signup (`interaction.type = 'tasting_signup'`) by someone who has never bought. The journey starts 3 days after the tasting |
| **Who enters** | Prospects (0 purchases) with a valid mobile and WhatsApp consent: today, the 32 people in segment 3 as their turn comes |
| **Who is excluded** | Anyone who buys between the tasting and day 3 (already converted); anyone without WhatsApp consent (fixed rule); anyone who entered this journey in the last 90 days; contacts pending in the identity review queue (we might be writing to a duplicate) |
| **Messages** | Day 3: WhatsApp with the wines tasted and 10% off, valid for 14 days. Day 10: reminder only if they have not bought. End |
| **Control group** | 20% of eligible people, chosen deterministically by customer number (`contact_id % 5 = 0`), **receive nothing**. Fixed so the same person never switches group |
| **How we know it worked** | % making their first purchase (online, or in store with an email) within 30 days of the tasting: treatment group vs control group. If the uplift does not pay for the 10% discount, drop the discount and test the recommendation alone |

Nothing is sent: the CRM produces the audience and defines how to measure it.

## Why the export has so few fields

Each segment's CSV contains only `contact_id`, first name, the channel address (email **or** mobile, never both) and preferred style. That is what a campaign needs. No amounts, history, city or the other channel: what is not exported cannot leak or be reused without permission.
