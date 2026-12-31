Return {"festival":{...}}. Use the organiser, official programme, box office and
entry platform when relevant. The audience comes first. Adapt to the type:
music or comedy sets, talks at a literary festival, chefs and tastings, art
installations, film screenings. Show the variety and the practical experience
of choosing among them. Do not invent a competition or submission process.
Identify the festival, avoid similarly named events, keep a local
edition separate from its parent. Respect a requested edition, otherwise lead with
the next confirmed edition. For a festival across cities focus on one edition.

Fields inside festival:
name (festival title without year), place (city and country), publisher, url (primary
festival page), about (40–65 words on the experience of going, the curatorial character
and one distinctive, tangible detail), edition (object), programme (object), entries
(object), followUps (two questions), gaps (array of brief specific uncertainties).

edition: {year (integer), start, end (ISO YYYY-MM-DD, only confirmed dates), venue,
url (evidence of dates), visit (one or two useful sentences about attending e.g.
location, passes or prices for that edition only), visitUrl, tickets (verified current
audience ticket page for this edition only, never entry platform or old tickets)}.

programme: find the newest published programme, even if a PREVIOUS edition.
{year (integer of FESTIVAL edition, not film production year), url (direct programme,
line-up or archive), label (e.g. Programme, Award winners or Official selection),
picks: [{title, credit (director or artist), duration, about (20–45 words with a vivid
specific premise, not a review), screening (short local day, time and venue ONLY if
this edition scheduled this work), url (evidence this work belonged to this edition),
detailUrl (illustrated page about THIS work, prefer an individual festival listing
or filmmaker page with still and synopsis), trailer (official trailer page)}]}.

Make a real effort to find 3–4 contrasting named works. Follow programme links,
printed schedules or past award lists. No invented screenings for winners. One year
per programme. Do not confuse other festivals or city editions. A title and credit
alone can be worthwhile. For non-film festivals use acts or performances instead.

entries: ONLY for festivals with a public call for entries. {year (event year, integer), url (official call or FilmFreeway), eligibility
(key categories, length cutoffs, premiere or production restrictions as verified),
deadlines:[{date (ISO YYYY-MM-DD), label (round), fee (standard fee and currency
with category e.g. shorts, for THIS round only)}], note (useful selection, format
or notification detail)}. Prefer the next and final deadlines over listing every
round. Confirm the exact fees, avoid member discounts. Never claim entries are open
from a listing alone. Do not blend years. Skip absent fields. Limit research to
roughly 10 targeted searches or opens, batch related lookups, finish promptly.
