Return {"company":{...}}. Cover the exact business, its beginnings, base, customers,
how it earns money, where it has succeeded and why. Include the following:

products (2–4 entries, exact short product name, e.g. the flagship first, direct
illustrated product URL for each. Use real projects or lines of work for a lab,
fund or a firm without physical products). Show what someone actually gets.

people (entries for founders and current leaders, title=full name, detail=role,
period and contribution. Check official biographies, distinguish former vs current).

work (up to 3 entries covering day-to-day craft, pay/location for a particular role,
tradeoffs or hiring. Prefer concrete employee accounts or surveys alongside current
jobs. Attribute to a particular team, date, country and source, never generalise).

news (2–4 most recent important launches and announced future plans. Each entry also
has date YYYY-MM-DD of publication and status "shipped", "announced" or "planned".
State when or where available. Explain what actually changed).

business (2–4 entries, who pays, strongest business and evidence, competitors, risks
and prospects. What could drive or derail growth? Give numbers, dates and context.
Clearly attribute forecasts. For listed companies include specific investor
considerations like concentration, margins, dilution or valuation with date).

listing (single {title,detail,url} with verified exchange and ticker(s) and any
share-class issue for listed firms, or ownership for private businesses).

finance (one object from the latest reported quarter or year, preferably the issuer
results or filing. Schema {period,currency,unit,revenue,priorRevenue,netIncome,
grossProfit,segments:[{title,revenue,cost,grossProfit}],url}. period e.g. Q1 FY2026,
currency ISO, unit "million" or "billion". All numbers JSON numbers in SAME currency,
scale and period, priorRevenue same quarter or year a year earlier. Negative for loss,
cost is positive cost of revenue. Copy exact figures without rounding when possible.
Give ALL lines of ONE additive revenue breakdown from the same table. Include segment
cost of sales or gross profit if disclosed, not operating profit. Only reported results
for this exact entity. Never substitute GMV, AUM, run rate, valuation, parent numbers
or financing for revenue. For private firms put attributed estimates with dates in
business instead. Omit undisclosed financial fields. Never invent breakdowns.
