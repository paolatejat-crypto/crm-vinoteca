# Video script (3 minutes)

Screen-record the live site and talk over it. Rehearse once.

## 1. The business and the problem · 0:00–0:20 · Home
"Vinoteca Lumbre sells in its store, online, and runs tastings. Each channel keeps customers its own way, so the shop thinks it has 1,363 customers, but they are really 335 people. It doesn't know who is who, or who it may legally contact."

## 2. One person, three sources · 0:20–1:05 · Contacts → search "Daniel Marín" (customer #53)
"This is Daniel. His customer number, 53, is minted by the CRM; it isn't his email. Down here are the rows exactly as they arrived: a web order in lower case, another with the phone written differently, and a tasting signup with no email at all. All three resolved into one person, and next to each one you can see which rule did it. Above, his whole history on one timeline, and his consent, with the row it came from."
*(Optional: open `/contacts/171` and show it redirects to #3: "this number was merged, but it still works".)*

## 3. The identity rule, from memory, code closed · 1:05–2:05
In your own words. The idea:
"I go from the strongest signal to the weakest, and a row that's resolved is never looked at again.
One: same email, trimmed and lower-cased, is the same person.
Two: no email, same mobile, put into a single +34 format.
Three: same mobile with different emails: I merge them but flag it, and the oldest number survives; the other isn't deleted, it points to the survivor.
Four: same name and same city with nothing else in common: **I don't merge them**. There are lots of María Garcías in Madrid; if I'm wrong, I mix up two people's purchases and consents. That goes to a queue for a human.
Five: if nothing matches, it's a new person.
Every decision is recorded in a link table, so I can explain any merge and undo it.
I checked it against the list of defects I injected: all 12 people with two emails were merged. Its limit: three couples share their home email and the rule merges them; the CRM detects and shows them."

## 4. One quality number and what to do · 2:05–2:45 · Data quality
"45% of contacts can't be reached on any channel. And 137 people have a valid email but no consent: 63 of them only shop in store, where nobody asks. The first thing the shop should do is ask for consent at the till, offering priority booking for tastings."

## 5. Close · 2:45–3:00 · Segments
"Segments are rules, not lists: if I save one and reopen it, it's recomputed. And consent isn't a filter you can switch off: it's fixed in every query."

---

### Cheat sheet for the rule
**E – M – M≠E – N+C – New**
Email → Mobile → Mobile with another email (merge and flag) → Name + City (DON'T merge, review) → New.
