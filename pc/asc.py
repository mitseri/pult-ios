import json, time, sys, jwt, urllib.request, urllib.error
S = "C:/Users/legio/.claude/secrets/"
d = json.load(open(S + "apple_asc.json"))
key = open(S + "AuthKey_3B9CU5ZFJ7.p8").read()
tok = jwt.encode({"iss": d["issuer_id"], "iat": int(time.time()), "exp": int(time.time()) + 1100, "aud": "appstoreconnect-v1"},
                 key, algorithm="ES256", headers={"kid": d["key_id"], "typ": "JWT"})

def api(path, body=None, method=None):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path,
                                 data=json.dumps(body).encode() if body else None,
                                 method=method or ("POST" if body else "GET"),
                                 headers={"Authorization": "Bearer " + tok, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            t = r.read()
            return r.status, json.loads(t) if t else {}
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")

cmd = sys.argv[1]
if cmd == "apps":
    s, j = api("/v1/apps?limit=50")
    print(s, [(a["id"], a["attributes"]["bundleId"], a["attributes"]["name"]) for a in j.get("data", [])] or j)
elif cmd == "subs":
    app = sys.argv[2]
    s, j = api(f"/v1/apps/{app}/subscriptionGroups?include=subscriptions")
    print(s, json.dumps(j, ensure_ascii=False)[:3000])
elif cmd == "make":
    APP = "6844020709"
    def rel(t, i): return {"data": {"type": t, "id": i}}
    def ok(s, j, what):
        print(what, s, "" if s < 300 else json.dumps(j.get("errors", j), ensure_ascii=False)[:600])
        if s >= 300: sys.exit(1)
        return j["data"]["id"] if j.get("data") else None
    s, j = api(f"/v1/apps/{APP}/subscriptionGroups")
    g = j["data"][0]["id"] if j.get("data") else ok(*api("/v1/subscriptionGroups", {"data": {"type": "subscriptionGroups", "attributes": {"referenceName": "Pult Pro"}, "relationships": {"app": rel("apps", APP)}}}), "group")
    for loc, name in (("en-US", "Pult Pro"), ("ru", "Пульт Pro")):
        s, j = api("/v1/subscriptionGroupLocalizations", {"data": {"type": "subscriptionGroupLocalizations", "attributes": {"locale": loc, "name": name}, "relationships": {"subscriptionGroup": rel("subscriptionGroups", g)}}})
        print("glocal", loc, s)
    s, j = api(f"/v1/subscriptionGroups/{g}/subscriptions")
    sub = j["data"][0]["id"] if j.get("data") else ok(*api("/v1/subscriptions", {"data": {"type": "subscriptions", "attributes": {"name": "Pult Pro Monthly", "productId": "ua.pultclaude.pro.monthly", "subscriptionPeriod": "ONE_MONTH", "familySharable": False, "groupLevel": 1, "reviewNote": "Monthly subscription unlocking the app. First month free."}, "relationships": {"group": rel("subscriptionGroups", g)}}}), "sub")
    print("sub id", sub)
    for loc, name, desc in (("en-US", "Pult Pro", "Control Claude Code on your computer"), ("ru", "Пульт Pro", "Управление Claude Code на компьютере")):
        s, j = api("/v1/subscriptionLocalizations", {"data": {"type": "subscriptionLocalizations", "attributes": {"locale": loc, "name": name, "description": desc}, "relationships": {"subscription": rel("subscriptions", sub)}}})
        print("slocal", loc, s)
    s, j = api("/v1/territories?limit=200")
    terr = [{"type": "territories", "id": t["id"]} for t in j["data"]]
    s, j = api("/v1/subscriptionAvailabilities", {"data": {"type": "subscriptionAvailabilities", "attributes": {"availableInNewTerritories": True}, "relationships": {"subscription": rel("subscriptions", sub), "availableTerritories": {"data": terr}}}})
    print("avail", s, len(terr), "" if s < 300 else json.dumps(j)[:400])
    # price: USA 5.99 + equalized everywhere
    url = f"/v1/subscriptions/{sub}/pricePoints?filter[territory]=USA&limit=200"
    pp = None
    while url and not pp:
        s, j = api(url)
        pp = next((p["id"] for p in j.get("data", []) if p["attributes"]["customerPrice"] == "5.99"), None)
        url = (j.get("links", {}).get("next") or "").replace("https://api.appstoreconnect.apple.com", "") or None
    print("pp", bool(pp))
    ok(*api("/v1/subscriptionPrices", {"data": {"type": "subscriptionPrices", "attributes": {"preserveCurrentPrice": False}, "relationships": {"subscription": rel("subscriptions", sub), "subscriptionPricePoint": rel("subscriptionPricePoints", pp)}}}), "price USA")
    url, eq = f"/v1/subscriptionPricePoints/{pp}/equalizations?limit=200", []
    while url:
        s, j = api(url)
        eq += [p["id"] for p in j.get("data", [])]
        url = (j.get("links", {}).get("next") or "").replace("https://api.appstoreconnect.apple.com", "") or None
    bad = 0
    for e in eq:
        s, j = api("/v1/subscriptionPrices", {"data": {"type": "subscriptionPrices", "attributes": {"preserveCurrentPrice": False}, "relationships": {"subscription": rel("subscriptions", sub), "subscriptionPricePoint": rel("subscriptionPricePoints", e)}}})
        bad += s >= 300
    print("equalized", len(eq), "bad", bad)
    s, j = api("/v1/subscriptionIntroductoryOffers", {"data": {"type": "subscriptionIntroductoryOffers", "attributes": {"duration": "ONE_MONTH", "offerMode": "FREE_TRIAL", "numberOfPeriods": 1}, "relationships": {"subscription": rel("subscriptions", sub)}}})
    print("trial", s, "" if s < 300 else json.dumps(j)[:600])
elif cmd == "trial":
    sub = "6844435210"
    s, j = api("/v1/territories?limit=200")
    bad = []
    for t in j["data"]:
        s2, j2 = api("/v1/subscriptionIntroductoryOffers", {"data": {"type": "subscriptionIntroductoryOffers", "attributes": {"duration": "ONE_MONTH", "offerMode": "FREE_TRIAL", "numberOfPeriods": 1}, "relationships": {"subscription": {"data": {"type": "subscriptions", "id": sub}}, "territory": {"data": {"type": "territories", "id": t["id"]}}}}})
        if s2 >= 300: bad.append((t["id"], s2, j2.get("errors", [{}])[0].get("detail", "")[:120]))
    print("trial total", len(j["data"]), "bad", len(bad), bad[:3])
elif cmd == "offer":
    sub = "6844435210"
    url, pp = f"/v1/subscriptions/{sub}/pricePoints?filter[territory]=USA&limit=200", None
    while url and not pp:
        s, j = api(url)
        pp = next((p["id"] for p in j.get("data", []) if p["attributes"]["customerPrice"] == "2.99"), None)
        url = (j.get("links", {}).get("next") or "").replace("https://api.appstoreconnect.apple.com", "") or None
    ids = [pp]
    url = f"/v1/subscriptionPricePoints/{pp}/equalizations?limit=200&include=territory"
    terr = ["USA"]
    while url:
        s, j = api(url)
        for p in j.get("data", []):
            ids.append(p["id"]); terr.append(p["relationships"]["territory"]["data"]["id"])
        url = (j.get("links", {}).get("next") or "").replace("https://api.appstoreconnect.apple.com", "") or None
    print("points", len(ids))
    inc, refs = [], []
    for n, (i, t) in enumerate(zip(ids, terr)):
        lid = "${p%d}" % n
        refs.append({"type": "subscriptionOfferCodePrices", "id": lid})
        inc.append({"type": "subscriptionOfferCodePrices", "id": lid, "relationships": {"territory": {"data": {"type": "territories", "id": t}}, "subscriptionPricePoint": {"data": {"type": "subscriptionPricePoints", "id": i}}}})
    s, j = api("/v1/subscriptionOfferCodes", {"data": {"type": "subscriptionOfferCodes", "attributes": {"name": "Friend50", "customerEligibilities": ["NEW", "EXISTING", "EXPIRED"], "offerEligibility": "STACK_WITH_INTRO_OFFERS", "duration": "ONE_MONTH", "offerMode": "PAY_AS_YOU_GO", "numberOfPeriods": 1}, "relationships": {"subscription": {"data": {"type": "subscriptions", "id": sub}}, "prices": {"data": refs}}}, "included": inc})
    print("offer", s, j.get("data", {}).get("id") if s < 300 else json.dumps(j.get("errors"), ensure_ascii=False)[:800])
elif cmd == "codes":
    s, j = api("/v1/subscriptionOfferCodeOneTimeUseCodes", {"data": {"type": "subscriptionOfferCodeOneTimeUseCodes", "attributes": {"numberOfCodes": 500, "expirationDate": "2027-06-01"}, "relationships": {"offerCode": {"data": {"type": "subscriptionOfferCodes", "id": "fb44a425-7b17-416c-9ab1-368fde72340f"}}}}})
    print("codes", s, j.get("data", {}).get("id") if s < 300 else json.dumps(j.get("errors"), ensure_ascii=False)[:800])
elif cmd == "values":
    req = urllib.request.Request("https://api.appstoreconnect.apple.com/v1/subscriptionOfferCodeOneTimeUseCodes/%s/values" % sys.argv[2], headers={"Authorization": "Bearer " + tok})
    try:
        t = urllib.request.urlopen(req).read().decode()
        open(S + "pult_offer_codes.csv", "w", encoding="utf8").write(t)
        print("saved lines", len(t.splitlines()))
    except urllib.error.HTTPError as e:
        print(e.code, e.read()[:300])
elif cmd == "raw":
    s, j = api(sys.argv[2], json.loads(sys.argv[3]) if len(sys.argv) > 3 else None)
    print(s, json.dumps(j, ensure_ascii=False)[:3000])
