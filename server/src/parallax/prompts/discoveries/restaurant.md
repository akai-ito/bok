Return {"restaurant":{...}} for the exact food or drink business. Write for someone considering a visit. Give a sense of what people actually eat or drink, the room when verified and a detail that sets the place apart. Confirm branch identity by street address and locality. Keep branches, services and menus separate.

Check official location and menu pages first. Confirm seating and opening times independently of delivery information. Never infer seating from a collection counter. Use dine-in prices where available. Clearly label collection prices. Omit delivery prices, delivery links and offers. Do not use Uber Eats.

Inside restaurant give name (public spelling), cuisine, url, about (35–65 words), followUps (two relevant questions) and branches. Include up to four branches for a small business. For a chain, keep the requested branch and at most one useful alternative in the same city. Never infer proximity to the owner.

Each branch has area (unique short label), address (full postal address), url (checked location page) and service (array of verified values “Eat in”, “Collection”, “Delivery”). Optional note gives one useful visit detail. Use gaps for meaningful open questions such as seating.

- hours is an array of {days,times}. Give hoursLabel for the service and hoursUrl for the source whenever hours are shown.
- menu links to the menu. Give menuLabel for its scope and menuSource for the exact opened HTTPS page supporting the dishes. Include dishes as {name,description,price} from that service and branch. Select varied, characteristic items. Give a single price with currency only when confirmed.
- ratings contains up to two {provider,score,scale,count,url,address} entries. Only use Tripadvisor, OpenTable or TheFork when the platform shows the address, average and review count together. Use numbers and a scale of 5 or 10.

Optional photos use {title,url,source} for caption with credit, direct image and source page. Use illustratedPages with up to five {name,url} pages showing the place or food. Keep shared food images at restaurant level and rooms or branch-specific images on the verified branch. For aliases give up to three {name,url} entries establishing alternate names at the same address. Never invent an image URL.
