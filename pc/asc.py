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
elif cmd == "reviewshot":
    import hashlib, os
    path = sys.argv[2]; data = open(path, "rb").read()
    s, j = api("/v1/subscriptionAppStoreReviewScreenshots", {"data": {"type": "subscriptionAppStoreReviewScreenshots", "attributes": {"fileName": os.path.basename(path), "fileSize": len(data)}, "relationships": {"subscription": {"data": {"type": "subscriptions", "id": "6844435210"}}}}})
    if s >= 300: print(s, j); sys.exit(1)
    sid = j["data"]["id"]
    for op in j["data"]["attributes"]["uploadOperations"]:
        part = data[op["offset"]:op["offset"] + op["length"]]
        r = urllib.request.Request(op["url"], data=part, method=op["method"], headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(r).read()
    s, j = api(f"/v1/subscriptionAppStoreReviewScreenshots/{sid}", {"data": {"type": "subscriptionAppStoreReviewScreenshots", "id": sid, "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}}, "PATCH")
    print("shot", s)
    s, j = api("/v1/subscriptions/6844435210")
    print("state", j["data"]["attributes"]["state"])
elif cmd == "check":
    V = "e2e6fcf0-aec7-41ba-9576-01f8e36be41e"
    s, j = api(f"/v1/appStoreVersions/{V}/build"); print("build:", (j.get("data") or {}).get("attributes", {}).get("version"))
    s, j = api(f"/v1/appStoreVersions/{V}/appStoreVersionLocalizations")
    for l in j.get("data", []):
        a = l["attributes"]
        print("loc", a["locale"], {k: bool(a.get(k)) for k in ("description", "keywords", "supportUrl", "privacyPolicyUrl", "marketingUrl", "whatsNew")})
        s2, j2 = api(f"/v1/appStoreVersionLocalizations/{l['id']}/appScreenshotSets?include=appScreenshots")
        print("  shots", [(x["attributes"]["screenshotDisplayType"], len(x["relationships"]["appScreenshots"]["data"])) for x in j2.get("data", [])])
    s, j = api(f"/v1/appStoreVersions/{V}/appStoreReviewDetail"); print("review detail:", bool(j.get("data")), {k: bool(v) for k, v in ((j.get("data") or {}).get("attributes") or {}).items()})
    s, j = api("/v1/apps/6844020709/appInfos")
    for i in j.get("data", []):
        print("appinfo", i["attributes"].get("appStoreState"), i["attributes"].get("appStoreAgeRating"))
        s2, j2 = api(f"/v1/appInfos/{i['id']}/appInfoLocalizations")
        for l in j2.get("data", []): print("  info", l["attributes"]["locale"], l["attributes"].get("name"), bool(l["attributes"].get("privacyPolicyUrl")))
        s2, j2 = api(f"/v1/appInfos/{i['id']}/primaryCategory"); print("  category", (j2.get("data") or {}).get("id"))
    s, j = api("/v1/apps/6844020709/builds?limit=3&sort=-uploadedDate"); print("builds", [(b["attributes"]["version"], b["attributes"]["processingState"]) for b in j.get("data", [])])
elif cmd == "meta":
    V, APP, SITE = "e2e6fcf0-aec7-41ba-9576-01f8e36be41e", "6844020709", "https://pult-site.laau-site.workers.dev"
    T = json.load(open(sys.argv[2], encoding="utf-8"))
    s, j = api(f"/v1/appStoreVersions/{V}/appStoreVersionLocalizations")
    loc = j["data"][0]["id"]
    print("version loc", api(f"/v1/appStoreVersionLocalizations/{loc}", {"data": {"type": "appStoreVersionLocalizations", "id": loc, "attributes": {
        "description": T["description"], "keywords": T["keywords"], "promotionalText": T["promo"],
        "supportUrl": SITE + "/support", "marketingUrl": SITE + "/"}}}, "PATCH")[0])
    print("copyright", api(f"/v1/appStoreVersions/{V}", {"data": {"type": "appStoreVersions", "id": V, "attributes": {"copyright": "2026 Пульт"}}}, "PATCH")[0])
    s, j = api(f"/v1/apps/{APP}/appInfos"); info = j["data"][0]["id"]
    s, j = api(f"/v1/appInfos/{info}/appInfoLocalizations"); il = j["data"][0]["id"]
    s, j = api(f"/v1/appInfoLocalizations/{il}", {"data": {"type": "appInfoLocalizations", "id": il, "attributes": {
        "subtitle": T["subtitle"], "privacyPolicyUrl": SITE + "/privacy"}}}, "PATCH"); print("info loc", s, "" if s < 300 else j)
    s, j = api(f"/v1/appInfos/{info}", {"data": {"type": "appInfos", "id": info, "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": "DEVELOPER_TOOLS"}},
        "secondaryCategory": {"data": {"type": "appCategories", "id": "PRODUCTIVITY"}}}}}, "PATCH"); print("category", s, "" if s < 300 else j)
    s, j = api(f"/v1/appInfos/{info}/ageRatingDeclaration"); ar = j["data"]
    attrs = {k: ("NONE" if isinstance(v, str) else False) for k, v in ar["attributes"].items() if isinstance(v, (str, bool))}
    s, j = api(f"/v1/ageRatingDeclarations/{ar['id']}", {"data": {"type": "ageRatingDeclarations", "id": ar["id"], "attributes": attrs}}, "PATCH")
    print("age", s, "" if s < 300 else j, list(attrs))
    s, j = api(f"/v1/apps/{APP}", {"data": {"type": "apps", "id": APP, "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}}, "PATCH"); print("rights", s)
    s, j = api(f"/v1/builds?filter[app]={APP}&sort=-uploadedDate&limit=1"); b = j["data"][0]
    print("enc", api(f"/v1/builds/{b['id']}", {"data": {"type": "builds", "id": b["id"], "attributes": {"usesNonExemptEncryption": False}}}, "PATCH")[0])
    s, j = api(f"/v1/appStoreVersions/{V}/relationships/build", {"data": {"type": "builds", "id": b["id"]}}, "PATCH")
    print("build", b["attributes"]["version"], s, "" if s < 300 else j)
elif cmd == "shots":
    import hashlib, glob, os
    from PIL import Image
    V = "e2e6fcf0-aec7-41ba-9576-01f8e36be41e"
    s, j = api(f"/v1/appStoreVersions/{V}/appStoreVersionLocalizations"); loc = j["data"][0]["id"]
    s, j = api("/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
        "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc}}}}})
    print("set", s); sid = j["data"]["id"]
    for f in sys.argv[2:]:
        im = Image.open(f).convert("RGB"); im = im.resize((1320, round(im.height * 1320 / im.width)), Image.LANCZOS)
        top = (im.height - 2868) // 2; im = im.crop((0, top, 1320, top + 2868))
        out = f[:-4] + "_69.png"; im.save(out); data = open(out, "rb").read()
        s, j = api("/v1/appScreenshots", {"data": {"type": "appScreenshots", "attributes": {"fileName": os.path.basename(out), "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": sid}}}}})
        shot = j["data"]["id"]
        for op in j["data"]["attributes"]["uploadOperations"]:
            part = data[op["offset"]:op["offset"] + op["length"]]
            r = urllib.request.Request(op["url"], data=part, method=op["method"], headers={h["name"]: h["value"] for h in op["requestHeaders"]})
            urllib.request.urlopen(r).read()
        s, j = api(f"/v1/appScreenshots/{shot}", {"data": {"type": "appScreenshots", "id": shot, "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}}, "PATCH")
        print(os.path.basename(f), s); os.remove(out)
elif cmd == "free":
    APP = "6844020709"
    s, j = api(f"/v1/apps/{APP}/appPricePoints?filter[territory]=USA&limit=200")
    pp = next(p for p in j["data"] if float(p["attributes"]["customerPrice"]) == 0)
    s, j = api("/v1/appPriceSchedules", {"data": {"type": "appPriceSchedules", "relationships": {
        "app": {"data": {"type": "apps", "id": APP}}, "baseTerritory": {"data": {"type": "territories", "id": "USA"}},
        "manualPrices": {"data": [{"type": "appPrices", "id": "${p0}"}]}}},
        "included": [{"type": "appPrices", "id": "${p0}", "attributes": {"startDate": None},
                      "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": pp["id"]}}}}]})
    print("price", s, "" if s < 300 else j)
    s, j = api("/v1/territories?limit=200"); terr = [t["id"] for t in j["data"]]
    inc = [{"type": "territoryAvailabilities", "id": f"${{t{i}}}", "attributes": {"available": True, "releaseDate": None, "preOrderEnabled": False},
            "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for i, t in enumerate(terr)]
    s, j = api("/v2/appAvailabilities", {"data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": True},
        "relationships": {"app": {"data": {"type": "apps", "id": APP}},
                          "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": x["id"]} for x in inc]}}}, "included": inc})
    print("availability", len(terr), s, "" if s < 300 else str(j)[:500])
elif cmd == "raw":
    s, j = api(sys.argv[2], json.loads(sys.argv[3]) if len(sys.argv) > 3 else None)
    print(s, json.dumps(j, ensure_ascii=False)[:3000])
