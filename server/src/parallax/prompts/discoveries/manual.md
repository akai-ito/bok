## Public request

Establish what `public_topic` refers to. Follow the actual question. Do not repeat an item in `avoid_these_previous_finds`. When the requested subject fits a named reader, return only {"research":"category"} with its exact lowercase category. The dedicated reader will receive the original public request.

For a general question outside those readers, answer with one compact, checkable finding. Choose an authoritative page illustrating the idea where possible. Compare genuinely different possibilities for an open question. Explain the mechanism or observation that makes the finding worth keeping.

Return one JSON object with title (4–72 characters), hook (a specific question, 8–115), body (two short paragraphs, 40–1100), publisher (2–80), url (primary page), why (10–240, the connection to the public topic) and images (up to three {title,url,source} objects, or []). Open each direct image URL and its source page. Include credits in title. Return NONE if no finding is supported.
