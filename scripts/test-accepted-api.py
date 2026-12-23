#!/usr/bin/env python3
"""Exercise the REST API in the isolated Docker test project."""
import base64
import http.cookiejar
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta
from uuid import uuid4

BASE = os.environ.get("KRUG_TEST_URL", "http://127.0.0.1:18080")
MAIL = os.environ.get("KRUG_TEST_MAIL", "http://127.0.0.1:18025")
PASSWORD = os.environ.get("KRUG_DEMO_PASSWORD", "Krug-demo-2026!")
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jgZsAAAAASUVORK5CYII=")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Browser:
    def __init__(self, number=None, email=None, password=PASSWORD):
        self.opener = urllib.request.build_opener(
            NoRedirect(), urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
        self.auth = {}
        if number is not None or email:
            address = email or f"demo-{number}@example.test"
            token = base64.b64encode(f"{address}:{password}".encode()).decode()
            self.auth = {"Authorization": f"Basic {token}"}
        self.auth, credentials = {}, self.auth
        self.csrf = self.request("GET", "/api/auth/csrf")["token"]
        self.auth = credentials

    def request(self, method, path, body=None, expected=200, raw=None, content_type=None):
        headers = dict(self.auth)
        if method not in ("GET", "HEAD"):
            headers["X-XSRF-TOKEN"] = self.csrf
        if body is not None:
            raw = json.dumps(body).encode()
            content_type = "application/json"
        if content_type:
            headers["Content-Type"] = content_type
        request = urllib.request.Request(BASE + path, data=raw, headers=headers, method=method)
        try:
            response = self.opener.open(request, timeout=35)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            data = response.read()
            if response.code != expected:
                raise AssertionError(f"{method} {path}: expected {expected}, got {response.code}: {data[:600]!r}")
            if response.headers.get("Content-Type","").startswith(("application/json","application/problem+json")):
                return json.loads(data)
            return data

    def post(self, path, body=None, expected=200):
        return self.request("POST", path, body, expected)

    def upload(self, path, expected=201):
        boundary = "krug-" + uuid4().hex
        raw = (f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="demo.png"\r\n'
               "Content-Type: image/png\r\n\r\n").encode() + PNG + f"\r\n--{boundary}--\r\n".encode()
        result=self.request("POST",path,expected=expected,raw=raw,content_type=f"multipart/form-data; boundary={boundary}")
        return result["id"] if expected==201 else result


def wait_ready():
    for _ in range(34):
        try:
            with urllib.request.urlopen(BASE+"/actuator/health",timeout=3) as response:
                if json.load(response)["status"]=="UP":
                    return
        except (OSError,ValueError):
            pass
        time.sleep(1)
    raise RuntimeError("API did not start")


def verify_registration():
    email=f"test-{uuid4().hex}@example.test"
    anonymous=Browser()
    anonymous.post("/api/auth/register",{"email":email,"fullName":"Регистрация API","password":PASSWORD},202)
    test_user=Browser(email=email)
    test_user.request("GET","/api/auth/me",expected=401)
    for _ in range(15):
        with urllib.request.urlopen(MAIL+"/api/v1/messages",timeout=4) as response:
            messages=json.load(response)["messages"]
        message=next((m for m in messages if any(address["Address"]==email for address in m["To"])),None)
        if message:
            break
        time.sleep(.5)
    assert message, "Confirmation mail did not arrive"
    with urllib.request.urlopen(MAIL+"/api/v1/message/"+message["ID"],timeout=4) as response:
        token=re.search(r"[?]token=([a-f0-9]+)",json.load(response)["Text"]).group(1)
    assert "Подтвердите адрес".encode() in anonymous.request("GET","/verify?token="+token)
    anonymous.request("POST","/verify",expected=302,raw=urllib.parse.urlencode({"token":token}).encode(),
                      content_type="application/x-www-form-urlencoded")
    assert test_user.request("GET","/api/auth/me")["roles"]==["PARTICIPANT"]
    assert test_user.request("GET","/api/account")["account"]["balance"]==0


def synthetic_group(rows, size):
    """Select a complete photographed ring from 07 on an isolated local-demo copy."""
    first={4:12, 5:16, 6:21}[size]
    items=rows(f"""SELECT i.id,i.owner_id,i.category_id,i.exchange_value,i.title,i.condition,
                p.default_pickup_point_id AS point
        FROM items i JOIN participants p ON p.id=i.owner_id
        WHERE p.id BETWEEN {first} AND {first+size-1} AND p.email='demo-' || p.id || '@example.test'
        AND i.id=CASE WHEN p.id<=21 THEN p.id+998 ELSE p.id+1007 END
        AND i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
        AND p.status='ACTIVE' AND p.email_verified
        AND NOT EXISTS(SELECT 1 FROM item_reservations ir WHERE ir.item_id=i.id)
        AND EXISTS(SELECT 1 FROM photos ph WHERE ph.item_id=i.id AND ph.file_name LIKE 'demo-catalog-%'
                   AND ph.size_bytes>100)
        ORDER BY p.id""")
    if len(items)!=size:
        raise AssertionError('Use a fresh synthetic local-demo copy with at least 33 catalogue items')
    return items


def create_items(admin,owners):
    stamp=uuid4().hex[:8]
    item_ids=[]
    for number,browser in owners.items():
        browser.request("PATCH","/api/profile",{"fullName":f"Участник {number}","pickupPointId":1+number%2},204)
        item_id=browser.post("/api/items",{"categoryId":13,"title":f"Вещь {number} {stamp}",
                "description":"Сквозной обмен на тестовой базе","condition":"GOOD","declaredValue":100},201)["id"]
        browser.post(f"/api/items/{item_id}/submit",expected=409)
        photo=browser.upload(f"/api/items/{item_id}/photos")
        assert browser.request("GET",f"/api/photos/{photo}")==PNG
        browser.post(f"/api/items/{item_id}/submit",expected=204)
        browser.upload(f"/api/items/{item_id}/photos",expected=409)
        assert browser.request("GET",f"/api/items/{item_id}")["item"]["submitted_for_review"]
        if number==4:
            admin.post(f"/api/items/{item_id}/moderation",{"approved":False,"value":95,"note":"Уточните описание"},204)
            rejected=browser.request("GET",f"/api/items/{item_id}")["item"]
            assert not rejected["submitted_for_review"] and rejected["exchange_value"]==100
            browser.post(f"/api/items/{item_id}/submit",{"description":"Дополненное описание"},204)
        pending=admin.request("GET",f"/api/items/search?pending=true&query={stamp}")
        assert any(row["id"]==item_id for row in pending["items"])
        browser.post(f"/api/items/{item_id}/moderation",{"approved":True,"value":100},403)
        note="Оценка подтверждена по фото"
        admin.post(f"/api/items/{item_id}/moderation",{"approved":True,"value":100,"note":note},204)
        assert browser.request("GET",f"/api/items/{item_id}")["item"]["moderation_comment"]==note
        assert not Browser(3).request("GET",f"/api/items/{item_id}")["item"].get("moderation_comment")
        item_ids.append(item_id)
    for i,browser in enumerate(owners.values()):
        browser.post(f"/api/items/{item_ids[i]}/wishes",{"categoryId":13,"targetItemId":item_ids[(i+1)%len(item_ids)]},201)
    return item_ids


def publication_and_open_choice(admin, owners):
    # A rare price isolates the graph from synthetic data, even with no explicit wish.
    stamp=uuid4().hex[:8]
    value=90000000+int(stamp,16)%10000000
    ids=[]
    for number, browser in owners.items():
        card={"title":f"Беспроводная колонка {stamp} {number}", "categoryId":109,
              "description":"Для ноутбука и телефона", "condition":"GOOD", "declaredValue":value}
        if ids:
            card["wishes"]=[{"categoryId":109,"targetItemId":ids[-1],"desiredCondition":"NEW"}]
        boundary="krug-"+uuid4().hex
        raw=(f'--{boundary}\r\nContent-Disposition: form-data; name="card"\r\nContent-Type: application/json\r\n\r\n'
             f'{json.dumps(card)}\r\n--{boundary}\r\nContent-Disposition: form-data; name="files"; filename="speaker.png"\r\n'
             'Content-Type: image/png\r\n\r\n').encode()+PNG+f"\r\n--{boundary}--\r\n".encode()
        if not ids:
            browser.request("POST","/api/items/publish",expected=400,raw=raw.replace(PNG,b"broken-image"),
                            content_type="multipart/form-data; boundary="+boundary)
            assert not browser.request("GET",f"/api/items/search?mine=true&query={stamp}&minValue={value}")["items"]
        item=browser.request("POST","/api/items/publish",expected=201,raw=raw,
                             content_type="multipart/form-data; boundary="+boundary)["id"]
        assert len(browser.request("GET", f"/api/items/{item}")["photos"])==1
        admin.post(f"/api/items/{item}/moderation",{"approved":True,"value":value},204)
        ids.append(item)
    first,second,third,last=ids
    search="/api/items/search?"+urllib.parse.urlencode(dict(query="колонки ноутбук",minValue=value,maxValue=value,
                                                              condition="GOOD",categoryId=109,sort="PRICE_ASC"))
    result=owners[4].request("GET",search)
    assert result["total"]>=4 and set(ids)<=set(row["id"] for row in result["items"])
    assert not owners[4].request("GET",search.replace("condition=GOOD","condition=USED"))["items"]
    parent=owners[4].request("GET",search.replace("categoryId=109","categoryId=101"))
    assert set(ids)<=set(row["id"] for row in parent["items"])
    prefix=owners[4].request("GET","/api/items/search?"+urllib.parse.urlencode(dict(query="колон",minValue=value,maxValue=value)))
    assert set(ids)<=set(row["id"] for row in prefix["items"])
    page=owners[4].request("GET","/api/items/search?sort=PRICE_DESC")
    prices=[row["exchange_value"] for row in page["items"]]
    assert prices==sorted(prices,reverse=True)
    if page["total"]>50:
        following=owners[4].request("GET","/api/items/search?sort=PRICE_DESC&offset=50")
        assert following["items"] and following["total"]==page["total"]
        assert not {r["id"] for r in page["items"]}.intersection(r["id"] for r in following["items"])
    assert owners[4].request("GET",search+"&offset="+str(result["total"]))["items"]==[]
    path=f"/api/items/{second}/wishes"
    explicit=owners[5].request("GET",f"/api/items/{second}")["wishes"]
    old=next(w["id"] for w in explicit if w["status"]=="ACTIVE")
    change={"categoryId":109,"targetItemId":first,"desiredCondition":"NEW"}
    assert owners[5].request("PUT",f"{path}/{old}",change)["id"]!=old
    opened=f"/api/items/{first}/open-to-offers"
    owners[4].request("PUT",opened,{"enabled":False},204)
    assert owners[7].post(f"/api/exchanges/proposals/{last}",{})["chainId"] is None
    owners[4].request("PUT",opened,{"enabled":True},204)
    preview=f"/api/exchanges/cycles/{first}?maxItems=4"
    ring=[first,last,third,second]
    assert any(c["itemIds"]==ring for c in owners[4].request("GET",preview))
    assert owners[7].post(f"/api/exchanges/proposals/{last}",{})["chainId"] is None
    # Two open links. Choosing the first target still cannot reserve the ring.
    last_path=f"/api/items/{last}/wishes"
    last_wish=next(w for w in owners[7].request("GET",f"/api/items/{last}")["wishes"] if w["status"]=="ACTIVE")
    owners[7].request("DELETE",f"{last_path}/{last_wish['id']}",expected=204)
    owners[7].request("PUT",f"/api/items/{last}/open-to-offers",{"enabled":True},204)
    assert any(c["itemIds"]==ring for c in owners[4].request("GET",preview))
    choice_path=f"/api/items/{first}/wishes"
    choice={"categoryId":109,"targetItemId":last}
    chosen=owners[4].post(choice_path,choice,201)["id"]
    assert owners[4].post(choice_path,choice,201)["id"]==chosen
    assert owners[4].post(f"/api/exchanges/proposals/{first}",{})["chainId"] is None
    for browser,item_id in zip(owners.values(),ids):
        assert not browser.request("GET",f"/api/items/{item_id}")["item"]["reserved"]
    # Another open card sees the same target just before the original ring takes it.
    waiting=owners[5].post("/api/items",{"categoryId":109,"title":f"Вторая колонка {stamp}",
            "description":"Вторая вещь для обмена","condition":"GOOD","declaredValue":value},201)["id"]
    owners[5].upload(f"/api/items/{waiting}/photos")
    owners[5].post(f"/api/items/{waiting}/submit",expected=204)
    admin.post(f"/api/items/{waiting}/moderation",{"approved":True,"value":value},204)
    assert any(c["itemIds"]==[waiting,last] for c in owners[5].request("GET",f"/api/exchanges/cycles/{waiting}?maxItems=2"))
    owners[7].post(last_path,{"categoryId":109,"targetItemId":third},201)
    chain=owners[7].post(f"/api/exchanges/proposals/{last}",{})["chainId"]
    assert chain
    detail=owners[4].request("GET",f"/api/exchanges/{chain}")
    assert {row["item_id"] for row in detail["reservations"]}==set(ids)
    assert all(row["decision_status"]=="PENDING" for row in detail["participants"])
    assert owners[4].post(choice_path,choice,201)["id"]==chosen
    assert owners[4].post(choice_path+"/selection",{"wishes":[choice]},201)["ids"]==[chosen]
    owners[4].post(choice_path+"/selection",{"wishes":[choice,dict(choice,targetItemId=waiting)]},409)
    owners[4].post(choice_path,dict(choice,desiredCondition="GOOD"),409)
    owners[5].post(choice_path,choice,403)
    owners[5].post(f"/api/items/{waiting}/wishes/selection",{"wishes":[choice]},400)
    assert not owners[5].request("GET",f"/api/items/{waiting}")["wishes"]
    assert all(row["offered_condition"]=="GOOD" and row["desired_photo_id"] for row in detail["links"])
    assert any(r["id"]==chain for r in owners[4].request("GET","/api/exchanges?section=pending"))
    assert owners[4].post(f"/api/exchanges/{chain}/decision",{"accepted":False})["status"]=="CANCELLED"
    assert not any(r["id"]==chain for r in owners[4].request("GET","/api/exchanges?section=pending"))
    assert any(r["id"]==chain for r in owners[4].request("GET","/api/exchanges?section=history"))
    # Retrying the same choice must not advance the queue or undo a rejection.
    assert owners[4].post(choice_path,choice,201)["id"]==chosen
    assert owners[6].post(f"/api/exchanges/proposals/{third}",{"maxItems":4})["chainId"] is None
    renewed=owners[4].request("PUT",f"{choice_path}/{chosen}",choice)["id"]
    assert renewed!=chosen
    assert owners[4].post(choice_path,choice,201)["id"]==renewed
    repeated=owners[6].post(f"/api/exchanges/proposals/{third}",{"maxItems":4})["chainId"]
    assert repeated and repeated!=chain
    assert any(link["wish_id"]==renewed for link in owners[4].request("GET",f"/api/exchanges/{repeated}")["links"])
    admin.post(f"/api/exchanges/{repeated}/cancel",{"reason":"Завершение проверки нового желания"})
    print("UC-01: multipart, search, replacement, opt-out, free choice, soft condition, refusal")


def main():
    wait_ready()
    with urllib.request.urlopen(BASE+"/v3/api-docs",timeout=10) as response:
        paths=json.load(response)["paths"]
    assert all(path in paths for path in ("/api/exchanges/cycles/{itemId}", "/api/transfers/{id}/intake",
                                         "/api/disputes/{id}/votes", "/api/admin/reconciliation",
                                         "/api/items/search", "/api/items/publish", "/api/items/{id}/open-to-offers",
                                         "/api/items/{id}/wishes/{wishId}", "/api/items/{id}/wishes/selection"))
    verify_registration()
    admin,operator,arbiter,colleague=map(Browser,(10,8,9,11))
    owners={number:Browser(number) for number in (4,5,6,7)}
    label=f"Справочник {uuid4().hex[:8]}"
    sample={"name":label,"description":"Тест полномочий","active":True}
    owners[4].post("/api/admin/categories",sample,403)
    cid=admin.post("/api/admin/categories",sample,201)["id"]
    assert any(row["id"]==cid for row in owners[4].request("GET","/api/categories"))
    admin.request("PUT",f"/api/admin/categories/{cid}",{**sample,"active":False})
    assert all(row["id"]!=cid for row in owners[4].request("GET","/api/categories"))
    point={"name":label,"address":"Тестовая улица, 1","city":"Санкт-Петербург","dailyFee":5,"status":"ACTIVE"}
    pid=admin.post("/api/admin/pickup-points",point,201)["id"]
    admin.request("PUT",f"/api/admin/pickup-points/{pid}",{**point,"status":"CLOSED"})
    assert all(row["id"]!=pid for row in owners[4].request("GET","/api/pickup-points"))
    assert any(row["id"]==pid and row["status"]=="CLOSED" for row in admin.request("GET","/api/admin/directories")["points"])
    item_ids=create_items(admin,owners)
    lead=owners[4]
    scan={"tolerance":20,"maxItems":4}
    start=item_ids[0]
    assert lead.post(f"/api/exchanges/candidates/{start}",scan)["outgoing"]==1
    assert lead.request("GET",f"/api/exchanges/cycles/{start}?maxItems=4")[0]["itemIds"]==item_ids
    chain=lead.post(f"/api/exchanges/proposals/{start}",scan)["chainId"]
    assert chain
    admin.request("PUT","/api/admin/participants/4/roles/PARTICIPANT",{"assigned":False},409)
    lead.request("PATCH","/api/profile",{"fullName":"Участник 4","pickupPointId":None},409)
    before=lead.request("GET","/api/profile")["profile"]
    lead.request("PATCH","/api/profile",{"fullName":"Участник 4"},204)
    after=lead.request("GET","/api/profile")["profile"]
    assert all(before[key]==after[key] for key in ("phone","default_pickup_point_id"))
    assert lead.request("GET","/api/auth/me")["pickupPointId"]==before["default_pickup_point_id"]
    assert lead.request("GET","/api/exchanges/reminders")["consents"] >= 1
    assert lead.post(f"/api/exchanges/proposals/{start}",scan)["chainId"] is None
    operator.post(f"/api/exchanges/{chain}/decision",{"accepted":True},403)
    lead.post(f"/api/items/{start}/wishes",{"categoryId":13},409)
    for i,browser in enumerate(owners.values()):
        answer=browser.post(f"/api/exchanges/{chain}/decision",{"accepted":True})
        assert answer["status"]==("CONFIRMED" if i==3 else "AWAITING_CONFIRMATION")
    detail=operator.request("GET",f"/api/exchanges/{chain}")
    transfers=detail["transfers"]
    assert len(transfers)==len(detail["reservations"])==4
    points={row["id"]:(row["source_pickup_point_id"],row["destination_pickup_point_id"]) for row in transfers}
    lead.request("PATCH","/api/profile",{"fullName":"Участник 4","pickupPointId":3},204)
    personal=lead.request("GET","/api/transfers?mine=true")
    assert all(4 in (row["sender_id"],row["recipient_id"]) for row in personal)
    current=[row for row in personal if row["chain_id"]==chain]
    assert len(current)==2 and all(row["source_label"] and row["destination_label"] for row in current)
    assert all(points[row["id"]]==(row["source_pickup_point_id"],row["destination_pickup_point_id"]) for row in current)
    first=transfers[0]["id"]
    owners[transfers[0]["recipient_id"]].post(f"/api/transfers/{first}/code",expected=409)
    lead.post(f"/api/transfers/{first}/intake",{"condition":"GOOD","accepted":True},403)
    routes={}
    for transfer in transfers:
        tid=transfer["id"]
        operator.post(f"/api/transfers/{tid}/intake",{"condition":"GOOD","accepted":True},204)
        routes.setdefault((transfer["source_pickup_point_id"],transfer["destination_pickup_point_id"]),[]).append(tid)
    assert all(t["intake_accepted"] for t in operator.request("GET",f"/api/exchanges/{chain}")["transfers"])
    for (origin,destination),ids in routes.items():
        if origin==destination:
            continue
        eligible=f"/api/transfers?dispatch=true&pointId={origin}&destinationId={destination}"
        lead.request("GET",eligible,expected=403)
        assert set(ids)<={row["id"] for row in operator.request("GET",eligible)}
        operator.post("/api/shipments",{"origin":pid,"destination":destination,"transferIds":ids},409)
        shipment=operator.post("/api/shipments",{"origin":origin,"destination":destination,"transferIds":ids},201)["id"]
        assert not set(ids).intersection(row["id"] for row in operator.request("GET",eligible))
        operator.post(f"/api/shipments/{shipment}/status",{"status":"IN_TRANSIT"},204)
        operator.post(f"/api/shipments/{shipment}/status",{"status":"ARRIVED"},204)
    admin.post(f"/api/exchanges/{chain}/complete",expected=409)
    assert lead.request("GET","/api/exchanges/reminders")["pickups"] >= 1
    for transfer in transfers:
        tid=transfer["id"]
        code=owners[transfer["recipient_id"]].post(f"/api/transfers/{tid}/code")["code"]
        wrong=f"{(int(code)+1)%100_000_000:08d}"
        operator.post(f"/api/transfers/{tid}/handover",{"code":wrong,"accepted":True},422)
        assert operator.post(f"/api/transfers/{tid}/handover",{"code":code,"accepted":True})["accepted"]
        operator.post(f"/api/transfers/{tid}/handover",{"code":code,"accepted":True},409)
    admin.post(f"/api/exchanges/{chain}/cancel",{"reason":"Все вещи получены"},409)
    admin.post(f"/api/exchanges/{chain}/complete",expected=204)
    detail=lead.request("GET",f"/api/exchanges/{chain}")
    assert detail["chain"]["status"]=="COMPLETED" and detail["reservations"]==[]
    completed_at=datetime.fromisoformat(detail["chain"]["completed_at"].replace("Z","+00:00"))
    closed=lead.request("GET",f"/api/transfers/{first}")["transfer"]
    assert datetime.fromisoformat(closed["claim_deadline"].replace("Z","+00:00"))==completed_at+timedelta(hours=24)
    archived=lead.request("GET",f"/api/items/{item_ids[1]}")
    assert not archived["item"]["publicly_available"]
    photo=archived["photos"][0]["id"]
    assert lead.request("GET",f"/api/photos/{photo}")==PNG
    outsider=Browser(3)
    outsider.request("GET",f"/api/items/{item_ids[1]}",expected=403)
    outsider.request("GET",f"/api/photos/{photo}",expected=403)
    print("UC-01, UC-02, UC-04: catalogue, reservations, consent, intake, shipments, codes, completion")
    claim=lead.post("/api/disputes",{"chainId":chain,"type":"CLAIM","reason":"Проверка арбитража"},201)["id"]
    assert any(r["id"]==chain for r in lead.request("GET","/api/exchanges?section=claimable"))
    proof=lead.upload(f"/api/disputes/{claim}/photos")
    preview=arbiter.request("GET",f"/api/disputes/{claim}")
    assert preview["dispute"]["can_take"] and not preview["photos"]
    arbiter.request("GET",f"/api/photos/{proof}",expected=403)
    Browser(1).request("GET",f"/api/photos/{proof}",expected=403)
    admin.post(f"/api/disputes/{claim}/assign",{"arbiterId":9},204)
    assert arbiter.request("GET",f"/api/photos/{proof}")==PNG
    arbiter.post(f"/api/disputes/{claim}/resolve",{"outcome":"COMPENSATE","explanation":"Проверено по акту","compensation":10},204)
    admin.post(f"/api/disputes/{claim}/settle",expected=409)
    assert lead.request("GET",f"/api/disputes/{claim}")["dispute"]["can_appeal"]
    appeal=lead.post(f"/api/disputes/{claim}/appeal",{"reason":"Пересмотр"},201)["id"]
    assert not lead.request("GET",f"/api/disputes/{claim}")["dispute"]["can_appeal"]
    assert not arbiter.request("GET",f"/api/disputes/{appeal}")["dispute"]["can_vote"]
    arbiter.post(f"/api/disputes/{appeal}/votes",{"decision":"UPHOLD"},403)
    for number in (1,2):
        admin.request("PUT",f"/api/admin/participants/{number}/roles/ARBITER",{"assigned":True},204)
    colleague.post(f"/api/disputes/{appeal}/votes",{"decision":"UPHOLD"})
    colleague.post(f"/api/disputes/{appeal}/votes",{"decision":"UPHOLD"},409)
    Browser(1).post(f"/api/disputes/{appeal}/votes",{"decision":"UPHOLD"})
    assert Browser(2).post(f"/api/disputes/{appeal}/votes",{"decision":"REVERSE"})["status"]=="RESOLVED"
    old_balance=lead.request("GET","/api/account")["account"]["balance"]
    admin.post(f"/api/disputes/{claim}/settle",expected=204)
    admin.post(f"/api/disputes/{claim}/settle",expected=204)
    assert lead.request("GET","/api/account")["account"]["balance"]==old_balance+10
    assert admin.post("/api/admin/reconciliation")["ok"]
    assert admin.request("GET",f"/api/disputes/{claim}")["dispute"]["settled"]
    rejected=lead.post("/api/disputes",{"chainId":chain,"transferId":first,"type":"CLAIM","reason":"Проверка отклонения"},201)["id"]
    arbiter.post(f"/api/disputes/{rejected}/assign",expected=204)
    arbiter.post(f"/api/disputes/{rejected}/resolve",{"outcome":"DISMISS","explanation":"Нет оснований"},204)
    decision=lead.request("GET",f"/api/disputes/{rejected}")["dispute"]
    assert decision["status"]=="REJECTED" and decision["can_appeal"]
    admin.request("PUT","/api/admin/participants/10/roles/ADMIN",{"assigned":False},409)
    lead.request("GET","/api/admin/audit",expected=403)
    assert isinstance(admin.post("/api/exchanges/expire?limit=1"),list)
    print("UC-03, UC-04: claim, evidence access, quorum, compensation once, reconciliation")
    other=create_items(admin,owners)
    cancelled=lead.post(f"/api/exchanges/proposals/{other[0]}",scan)["chainId"]
    assert admin.post(f"/api/exchanges/{cancelled}/cancel",{"reason":"Отмена на согласовании"})["completed"]
    replacement=lead.post(f"/api/exchanges/proposals/{other[0]}",scan)["chainId"]
    assert replacement and replacement!=cancelled
    for browser in owners.values():
        browser.post(f"/api/exchanges/{replacement}/decision",{"accepted":True})
    work=operator.request("GET",f"/api/exchanges/{replacement}")["transfers"][0]["id"]
    operator.post(f"/api/transfers/{work}/intake",{"condition":"GOOD","accepted":True},204)
    assert not admin.post(f"/api/exchanges/{replacement}/cancel",{"reason":"Отмена после сдачи"})["completed"]
    lead.post("/api/disputes",{"chainId":replacement,"type":"CLAIM","reason":"Идёт возврат"},409)
    assert len(lead.request("GET",f"/api/exchanges/{replacement}")["reservations"])==4
    operator.post(f"/api/transfers/{work}/return",{"note":"Вещь возвращена отправителю"},204)
    finished=lead.request("GET",f"/api/exchanges/{replacement}")
    assert finished["chain"]["status"]=="CANCELLED" and not finished["reservations"]
    assert any(t["id"]==work and t["final_outcome"]=="RETURNED" for t in finished["transfers"])
    print("UC-03: cancellation, replacement proposal, return and atomic reservation release")
    publication_and_open_choice(admin,owners)
    print(f"Registration, four roles and Swagger checked ({len(paths)} API routes). Chain {chain} completed.")


if __name__=="__main__":
    main()
