#!/usr/bin/env python3
"""Independent regression scenarios on the isolated Avito copy (never the demo DB)."""
import argparse
import collections
import concurrent.futures
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
from uuid import uuid4
from urllib.request import urlopen

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('accepted_api', HERE / 'test-accepted-api.py')
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
DB = os.environ.get('KRUG_TEST_DATABASE', 'krug_avito_fullcheck')
if not DB.startswith('krug_avito_fullcheck') or api.BASE != 'http://127.0.0.1:18081':
    raise SystemExit('Use the isolated Avito test database and application on port 18081.')

covered = set()
successful = set()
requests = 0
original_request = api.Browser.request


def tracked(self, method, path, *args, **kwargs):
    global requests
    result = original_request(self, method, path, *args, **kwargs)
    requests += 1
    route=(method, path.split('?')[0])
    covered.add(route)
    expected=kwargs.get('expected',args[1] if len(args)>1 else 200)
    if 200<=expected<300:
        successful.add(route)
    return result


api.Browser.request = tracked


def db(sql):
    return subprocess.check_output(['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', DB, '-c', sql], text=True).strip()


def rows(sql):
    return json.loads(db('SELECT coalesce(json_agg(t),\'[]\') FROM (' + sql + ') t'))


def available():
    return rows("""SELECT i.id,i.owner_id,i.category_id,i.exchange_value,i.title,i.condition,p.default_pickup_point_id AS point
        FROM items i JOIN participants p ON p.id=i.owner_id
        WHERE i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
        AND p.status='ACTIVE' AND p.email_verified AND p.default_pickup_point_id IS NOT NULL
        AND NOT EXISTS(SELECT 1 FROM item_reservations ir WHERE ir.item_id=i.id)
        AND EXISTS(SELECT 1 FROM photos ph WHERE ph.item_id=i.id AND ph.file_name LIKE 'avito-%')
        ORDER BY i.id""")


used = set()
used_owners = set()


def group(size, category_only=False):
    live = available()
    by_category = collections.defaultdict(list)
    for row in live:
        by_category[row['category_id']].append(row)
    buckets = collections.defaultdict(list)
    for row in live:
        if not 1001 <= row['id'] <= 4000 or row['id'] in used or row['owner_id'] in used_owners:
            continue
        if category_only and sum(abs(other['exchange_value'] - row['exchange_value']) <= 20
                                 for other in by_category[row['category_id']]) != 1:
            continue
        buckets[row['exchange_value'] // 20].append(row)
    for _, bucket in sorted(buckets.items(), key=lambda pair: (-len(pair[1]), pair[0])):
        selected = []
        for row in bucket:
            if row['owner_id'] in {r['owner_id'] for r in selected}:
                continue
            if category_only and row['category_id'] in {r['category_id'] for r in selected}:
                continue
            selected.append(row)
            if len(selected) == size:
                used.update(r['id'] for r in selected)
                used_owners.update(r['owner_id'] for r in selected)
                return selected
    raise AssertionError(f'No eligible group for {size} items')


def owner(row):
    return api.Browser(row['owner_id'])


def prepare(items, photo_prefix='avito-'):
    for index, row in enumerate(items):
        browser = owner(row)
        profile = browser.request('GET', '/api/profile')['profile']
        browser.request('PATCH', '/api/profile', {'fullName': profile['full_name'],
                        'phone': profile.get('phone'), 'pickupPointId': 1 + index % 2}, 204)
        details = browser.request('GET', f"/api/items/{row['id']}")
        assert any(p['file_name'].startswith(photo_prefix) for p in details['photos'])
        for wish in details['wishes']:
            if wish['status'] == 'ACTIVE':
                browser.request('DELETE', f"/api/items/{row['id']}/wishes/{wish['id']}", expected=204)
        # This fixture needs an incomplete path to stay incomplete until the last wish.
        browser.request('PUT', f"/api/items/{row['id']}/open-to-offers", {'enabled':False}, expected=204)
        row['point'] = 1 + index % 2


def wish(source, target, category_only=False):
    body = {'categoryId': target['category_id']}
    if not category_only:
        body['targetItemId'] = target['id']
    return owner(source).post(f"/api/items/{source['id']}/wishes", body, 201)['id']


def ring(items, category_only=False):
    prepare(items)
    for source, target in zip(items, items[1:] + items[:1]):
        wish(source, target, category_only)


def cycles(items, maximum=None):
    start = items[0]
    return owner(start).request('GET', f"/api/exchanges/cycles/{start['id']}?tolerance=20&maxItems={maximum or len(items)}")


def propose(row, max_items=None):
    return owner(row).post(f"/api/exchanges/proposals/{row['id']}",
                           {'tolerance': 20, 'maxItems': max_items or 8, 'confirmationHours': 24})['chainId']


def detail(chain, actor=10):
    return api.Browser(actor).request('GET', f'/api/exchanges/{chain}')


def assert_ring(chain, expected, size):
    state = detail(chain)
    assert len(state['links']) == len(state['reservations']) == size, state
    assert {l['offered_item_id']: l['desired_item_id'] for l in state['links']} == {
        a['id']: b['id'] for a, b in zip(expected, expected[1:] + expected[:1])}
    return state


def agree(chain, expected):
    for index, row in enumerate(expected):
        result = owner(row).post(f'/api/exchanges/{chain}/decision', {'accepted': True})
        assert result['status'] == ('CONFIRMED' if index == len(expected)-1 else 'AWAITING_CONFIRMATION'), result
    assert len(detail(chain)['transfers']) == len(expected)


def deliver(chain, check_codes=True):
    operator = api.Browser(8)
    admin = api.Browser(10)
    transfers = detail(chain)['transfers']
    assert transfers
    for transfer in transfers:
        tid = transfer['id']
        operator.request('GET', f'/api/transfers/{tid}')
        assert any(t['id'] == tid for t in operator.request('GET', '/api/transfers'))
        actual = rows(f"SELECT condition FROM items WHERE id={transfer['item_id']}")[0]['condition']
        operator.post(f'/api/transfers/{tid}/intake', {'condition': actual, 'accepted': True}, 204)
    routes = collections.defaultdict(list)
    for transfer in transfers:
        routes[transfer['source_pickup_point_id'], transfer['destination_pickup_point_id']].append(transfer['id'])
    assert any(a != b for a,b in routes)
    for (a,b), ids in routes.items():
        if a == b:
            continue
        shipment = operator.post('/api/shipments', {'origin': a, 'destination': b, 'transferIds': ids}, 201)['id']
        assert any(s['id'] == shipment for s in operator.request('GET', '/api/shipments'))
        operator.post(f'/api/shipments/{shipment}/status', {'status':'ARRIVED'}, 409)
        operator.post(f'/api/shipments/{shipment}/status', {'status':'IN_TRANSIT'}, 204)
        operator.post(f'/api/shipments/{shipment}/status', {'status':'ARRIVED'}, 204)
    admin.post(f'/api/exchanges/{chain}/complete', expected=409)
    for index, transfer in enumerate(transfers):
        tid = transfer['id']
        recipient = api.Browser(transfer['recipient_id'])
        code = recipient.post(f'/api/transfers/{tid}/code')['code']
        if check_codes and index == 0:
            operator.post(f'/api/transfers/{tid}/handover', {'code':f'{(int(code)+1)%100_000_000:08d}','accepted': True}, 422)
        assert operator.post(f'/api/transfers/{tid}/handover', {'code':code,'accepted':True})['accepted']
    admin.post(f'/api/exchanges/{chain}/complete', expected=204)
    end = detail(chain)
    assert end['chain']['status']=='COMPLETED' and not end['reservations']
    assert all(t['delivery_status']=='RECEIVED' for t in end['transfers'])
    assert db(f"SELECT count(*) FROM items WHERE id IN ({','.join(str(t['item_id']) for t in transfers)}) AND availability_status='ARCHIVED'") == str(len(transfers))


def exact_six():
    items = group(6)
    ring(items)
    start = items[0]
    api.Browser(1).post(f"/api/exchanges/candidates/{start['id']}", {'tolerance':20},403)
    assert owner(start).post(f"/api/exchanges/candidates/{start['id']}", {'tolerance':20,'maxItems':6})['outgoing']==1
    assert cycles(items,5)==[]
    assert [r['id'] for r in items] in [r['itemIds'] for r in cycles(items)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda row:propose(row,6), items[:2]))
    chain = next(c for c in results if c is not None)
    assert sum(c is not None for c in results)==1
    assert_ring(chain,items,6)
    api.Browser(1).request('GET',f'/api/exchanges/{chain}',expected=403)
    agree(chain,items)
    deliver(chain)
    print(f'PASS UC-01/02/04 exact 6; race; full delivery; chain {chain}; items {[r["id"] for r in items]}',flush=True)
    return chain,items


def category_five():
    items = group(5, category_only=True)
    ring(items,True)
    result = cycles(items)
    assert [r['id'] for r in items] in [r['itemIds'] for r in result], result
    chain = propose(items[0],5)
    assert_ring(chain,items,5)
    assert all(w['target_item_id'] is None for r in items for w in owner(r).request('GET',f"/api/items/{r['id']}")['wishes'] if w['status']=='ACTIVE')
    agree(chain,items)
    deliver(chain,False)
    print(f'PASS UC-01/02/04 category only 5; chain {chain}; items {[r["id"] for r in items]}',flush=True)


def branching():
    items = group(5)
    prepare(items)
    a,b,c,d,e=items
    for source,target in ((a,b),(a,e),(b,c),(e,c),(c,d),(d,a)):
        wish(source,target)
    found = [r['itemIds'] for r in cycles(items,4)]
    expected = [[r['id'] for r in group] for group in ([a,b,c,d],[a,e,c,d])]
    assert all(path in found for path in expected), found
    first = propose(a,4)
    state = detail(first)
    chosen = {l['offered_item_id'] for l in state['links']}
    refusal = b if b['id'] in chosen else e
    owner(refusal).post(f'/api/exchanges/{first}/decision', {'accepted':False})
    cancelled=detail(first)
    assert cancelled['chain']['status']=='CANCELLED' and not cancelled['reservations']
    second = propose(a,4)
    assert second and second!=first
    new_chosen={l['offered_item_id'] for l in detail(second)['links']}
    assert new_chosen!=chosen and refusal['id'] not in new_chosen
    api.Browser(10).post(f'/api/exchanges/{second}/cancel',{'reason':'Завершение независимой проверки альтернатив'})
    print(f'PASS UC-01/03 two distinct 4-node cycles, refusal releases all, new proposal {first} → {second}',flush=True)


def access_and_accounts():
    admin=api.Browser(10)
    user=api.Browser(4)
    assert admin.request('GET','/api/account?fund=true')['account']['account_type']=='FUND'
    user.request('GET','/api/account?fund=true',expected=403)
    assert admin.request('GET','/api/admin/participants?query=demo-4%40example.test')
    assert isinstance(admin.request('GET','/api/admin/risk-signals'),list)
    assert isinstance(admin.request('GET','/api/admin/audit'),list)
    user.request('GET','/api/admin/risk-signals',expected=403)
    old=user.request('GET','/api/account')['account']['balance']
    op=str(uuid4())
    body={'contributorId':4,'amount':1,'operationId':op}
    user.post('/api/account/fund/deposits',body,403)
    admin.post('/api/account/fund/deposits',body)
    admin.post('/api/account/fund/deposits',body)
    assert user.request('GET','/api/account')['account']['balance']==old-1
    admin.post('/api/account/fund/deposits',{**body,'amount':2},409)
    assert admin.post('/api/admin/reconciliation')['ok']
    print('PASS UC-04 fund deposit idempotency, ledger reconciliation, RBAC',flush=True)


def priority_and_maximum():
    items=group(7)
    prepare(items)
    a,b,c,d,e,f,g=items
    # The later offered path receives the new object through the older wish.
    for source,target in ((g,a),(d,a),(a,b),(b,c),(c,d),(a,e),(e,f),(f,g)):
        wish(source,target)
    result=cycles(items,4)
    assert result[0]['itemIds']==[a['id'],e['id'],f['id'],g['id']],result[:2]
    selected=propose(a,4)
    assert_ring(selected,[a,e,f,g],4)
    api.Browser(10).post(f'/api/exchanges/{selected}/cancel',{'reason':'Контроль приоритета завершён'})
    long=group(8)
    prepare(long)
    for a,b in zip(long,long[1:]):
        wish(a,b)
    assert cycles(long,8)==[]
    assert propose(long[0],8) is None
    wish(long[-1],long[0])
    assert cycles(long,7)==[]
    assert [r['id'] for r in long] in [r['itemIds'] for r in cycles(long,8)]
    owner(long[0]).request('GET',f"/api/exchanges/cycles/{long[0]['id']}?maxItems=9",expected=400)
    chain=propose(long[0],8)
    assert_ring(chain,long,8)
    agree(chain,long)
    deliver(chain,False)
    print(f'PASS oldest incoming wish, open path excluded, 8-item upper bound, chain {chain} completed',flush=True)


def intake_all(chain):
    operator=api.Browser(8)
    transfers=detail(chain)['transfers']
    for t in transfers:
        condition=rows(f"SELECT condition FROM items WHERE id={t['item_id']}")[0]['condition']
        operator.post(f"/api/transfers/{t['id']}/intake",{'condition':condition,'accepted':True},204)
    return transfers


def ship_all(transfers):
    operator=api.Browser(8)
    routes=collections.defaultdict(list)
    for t in transfers:
        if t['source_pickup_point_id']!=t['destination_pickup_point_id']:
            routes[t['source_pickup_point_id'],t['destination_pickup_point_id']].append(t['id'])
    shipments=[]
    for (a,b),ids in routes.items():
        ship=operator.post('/api/shipments',{'origin':a,'destination':b,'transferIds':ids},201)['id']
        operator.post(f'/api/shipments/{ship}/status',{'status':'IN_TRANSIT'},204)
        operator.post(f'/api/shipments/{ship}/status',{'status':'ARRIVED'},204)
        shipments.append(ship)
    return shipments


def incident_and_return():
    items=group(4)
    ring(items)
    chain=propose(items[0],4)
    assert_ring(chain,items,4)
    admin,operator,arbiter=map(api.Browser,(10,8,9))
    admin.request('PUT',f"/api/admin/participants/{items[0]['owner_id']}/status",
                  {'status':'BLOCKED','reason':'Активная цепочка'},409)
    agree(chain,items)
    t=detail(chain)['transfers'][0]
    tid=t['id']
    operator.post(f'/api/transfers/{tid}/intake',{'condition':'DAMAGED','accepted':False},400)
    operator.post(f'/api/transfers/{tid}/intake',{'condition':'DAMAGED','accepted':False,'note':'Повреждение упаковки'},204)
    assert operator.request('GET',f'/api/transfers/{tid}')['acts'][0]['outcome']=='REJECTED'
    photo=operator.upload(f'/api/transfers/{tid}/photos')
    assert api.Browser(t['sender_id']).request('GET',f'/api/photos/{photo}')==api.PNG
    api.Browser(1).request('GET',f'/api/photos/{photo}',expected=403)
    assert operator.request('GET',f'/api/transfers/{tid}')['photos']
    transfers=intake_all(chain)
    condition=rows(f"SELECT condition FROM items WHERE id={t['item_id']}")[0]['condition']
    operator.post(f'/api/transfers/{tid}/intake',{'condition':condition,'accepted':True},204)
    assert sum(a['outcome']=='ACCEPTED' for a in operator.request('GET',f'/api/transfers/{tid}')['acts'])==1
    route=next(t for t in transfers if t['source_pickup_point_id']!=t['destination_pickup_point_id'])
    body={'origin':route['source_pickup_point_id'],'destination':route['destination_pickup_point_id'],'transferIds':[route['id']]}
    first=operator.post('/api/shipments',body,201)['id']
    operator.post(f'/api/shipments/{first}/status',{'status':'CANCELLED'},204)
    assert operator.request('GET',f"/api/transfers/{route['id']}")['transfer']['shipment_id'] is None
    shipment=operator.post('/api/shipments',body,201)['id']
    operator.post(f'/api/shipments/{shipment}/status',{'status':'IN_TRANSIT'},204)
    admin.post(f'/api/exchanges/{chain}/cancel',{'reason':'Рейс ещё в пути'},409)
    operator.post(f'/api/shipments/{shipment}/status',{'status':'INCIDENT'},400)
    operator.post(f'/api/shipments/{shipment}/status',{'status':'INCIDENT','reason':'Повреждение транспорта'},204)
    assert operator.request('GET',f"/api/transfers/{route['id']}")['transfer']['delivery_status']=='FAILED'
    recipient=api.Browser(route['recipient_id'])
    claim=recipient.post('/api/disputes',{'chainId':chain,'transferId':route['id'],'type':'CLAIM','reason':'Инцидент в рейсе'},201)['id']
    assert any(d['id']==claim for d in recipient.request('GET','/api/disputes'))
    assert recipient.request('GET',f'/api/disputes/{claim}')['dispute']['status']=='OPEN'
    recipient.post('/api/disputes',{'chainId':chain,'transferId':route['id'],'type':'CLAIM','reason':'Дубликат'},409)
    admin.post(f'/api/exchanges/{chain}/cancel',{'reason':'Открытая претензия'},409)
    admin.post(f'/api/disputes/{claim}/assign',{'arbiterId':9},204)
    arbiter.post(f'/api/disputes/{claim}/resolve',{'outcome':'RETURN','explanation':'Вернуть вещи владельцам'},204)
    # A pending return must block a second decision on the same transfer.
    recipient.post('/api/disputes',{'chainId':chain,'transferId':route['id'],'type':'CLAIM','reason':'Повторный возврат'},409)
    # Advance only the test fixture's appeal clock.
    db(f"UPDATE disputes SET opened_at=now()-interval '26 hours', resolved_at=now()-interval '25 hours' WHERE id={claim}")
    # Reproduce historical duplicate decisions on this isolated fixture only.
    duplicates=db(f"""INSERT INTO disputes(chain_id,transfer_id,opened_by,responsible_arbiter_id,dispute_type,
                                          status,reason,decision_text,outcome,opened_at,resolved_at)
        SELECT chain_id,transfer_id,opened_by,responsible_arbiter_id,dispute_type,
               status,reason,decision_text,outcome,opened_at,resolved_at
        FROM disputes CROSS JOIN generate_series(1,2) WHERE id={claim} RETURNING id""").splitlines()
    assert len(duplicates)==2
    admin.post(f'/api/disputes/{claim}/settle',expected=204)
    admin.post(f'/api/disputes/{duplicates[0]}/settle',expected=204)
    returned=operator.request('GET',f"/api/transfers/{route['id']}")['transfer']
    assert returned['return_required'] and not returned['can_pickup'] and returned['code_expires_at'] is None
    recipient.post(f"/api/transfers/{route['id']}/code",expected=409)
    operator.post(f"/api/transfers/{route['id']}/return",{'note':'Возврат отправителю'},204)
    admin.post(f'/api/disputes/{duplicates[1]}/settle',expected=204)
    once=operator.request('GET',f"/api/transfers/{route['id']}")['transfer']
    assert once['final_outcome']=='RETURNED' and not once['return_required']
    assert not admin.post(f'/api/exchanges/{chain}/cancel',{'reason':'Возврат из-за инцидента'})['completed']
    for t in detail(chain)['transfers']:
        if t['return_required']:
            operator.post(f"/api/transfers/{t['id']}/return",{'note':'Возврат после инцидента'},204)
    end=detail(chain)
    assert end['chain']['status']=='CANCELLED' and not end['reservations']
    assert all(t['final_outcome']=='RETURNED' for t in end['transfers'])
    print(f'PASS UC-02/03 refused intake, reinspection, evidence, cancelled shipment, incident, dispute, all returns; chain {chain}',flush=True)


def refusal_and_storage():
    items=group(4)
    ring(items)
    chain=propose(items[0],4)
    agree(chain,items)
    transfers=intake_all(chain)
    ship_all(transfers)
    admin,operator,arbiter=map(api.Browser,(10,8,9))
    first,refused=transfers[:2]
    first_recipient=api.Browser(first['recipient_id'])
    code=first_recipient.post(f"/api/transfers/{first['id']}/code")['code']
    operator.post(f"/api/transfers/{first['id']}/handover",{'code':code,'accepted':True})
    assert detail(chain)['chain']['status']=='IN_PROGRESS'
    admin.post(f'/api/exchanges/{chain}/complete',expected=409)
    recipient=api.Browser(refused['recipient_id'])
    code=recipient.post(f"/api/transfers/{refused['id']}/code")['code']
    claim=operator.post(f"/api/transfers/{refused['id']}/handover",
                        {'code':code,'accepted':False,'reason':'Состояние не соответствует'})['disputeId']
    assert claim
    api.Browser(transfers[-1]['recipient_id']).post(f"/api/transfers/{transfers[-1]['id']}/code",expected=409)
    admin.post(f'/api/disputes/{claim}/assign',{'arbiterId':9},204)
    arbiter.post(f'/api/disputes/{claim}/resolve',{'outcome':'CONTINUE','explanation':'Повторное согласование выдачи'},204)
    db(f"UPDATE disputes SET opened_at=now()-interval '26 hours', resolved_at=now()-interval '25 hours' WHERE id={claim}")
    admin.post(f'/api/disputes/{claim}/settle',expected=204)
    assert operator.request('GET',f"/api/transfers/{refused['id']}")['transfer']['delivery_status']=='READY_FOR_PICKUP'
    # Set a known fee in the isolated database to test payment and duplicate protection.
    db(f"UPDATE transfers SET storage_fee_due=3 WHERE id={refused['id']}")
    balance=recipient.request('GET','/api/account')['account']['balance']
    assert balance>=3
    api.Browser(1).post(f"/api/transfers/{refused['id']}/storage-payment",expected=403)
    recipient.post(f"/api/transfers/{refused['id']}/storage-payment")
    recipient.post(f"/api/transfers/{refused['id']}/storage-payment",expected=409)
    assert recipient.request('GET','/api/account')['account']['balance']==balance-3
    for t in transfers[1:]:
        receiver=api.Browser(t['recipient_id'])
        code=receiver.post(f"/api/transfers/{t['id']}/code")['code']
        operator.post(f"/api/transfers/{t['id']}/handover",{'code':code,'accepted':True})
    admin.post(f'/api/exchanges/{chain}/complete',expected=204)
    assert detail(chain)['chain']['status']=='COMPLETED'
    assert admin.post('/api/admin/reconciliation')['ok']
    print(f'PASS UC-02/03/04 partial pickup, refusal, blocked pickups, arbitration, storage payment once, full closure {chain}',flush=True)


def expiry_and_role_changes():
    admin=api.Browser(10)
    due=rows("SELECT id FROM exchange_chains WHERE status='AWAITING_CONFIRMATION' AND confirmation_deadline<now() ORDER BY confirmation_deadline,id LIMIT 1")
    if due:
        chain=due[0]['id']
        returned=admin.post('/api/exchanges/expire?limit=1')
        assert returned and returned[0]['chainId']==chain
        assert detail(chain)['chain']['status']=='CANCELLED' and not detail(chain)['reservations']
    else:
        items=group(4)
        ring(items)
        # Issue a short-lived real offer. Do not disable the immutability trigger.
        chain=int(db(f"SELECT propose_exchange({items[0]['id']},20,4,interval '1 second')"))
        db(f"SELECT pg_sleep(greatest(0,extract(epoch FROM confirmation_deadline-clock_timestamp()))+0.05) FROM exchange_chains WHERE id={chain}")
        assert any(r['chainId']==chain for r in admin.post('/api/exchanges/expire?limit=1000'))
        assert detail(chain)['chain']['status']=='CANCELLED' and not detail(chain)['reservations']
    target=rows("""SELECT p.id FROM participants p WHERE p.email_verified AND p.status='ACTIVE' AND p.id>11
        AND NOT EXISTS(SELECT 1 FROM chain_participants cp JOIN exchange_chains c ON c.id=cp.chain_id
        WHERE cp.participant_id=p.id AND c.status IN ('AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS'))
        ORDER BY p.id LIMIT 1""")[0]['id']
    browser=api.Browser(target)
    assert browser.request('GET','/api/auth/me')['roles']==['PARTICIPANT']
    browser.request('PUT',f'/api/admin/participants/{target}/roles/OPERATOR',{'assigned':True},403)
    admin.request('PUT',f'/api/admin/participants/{target}/roles/OPERATOR',{'assigned':True},204)
    assert 'OPERATOR' in browser.request('GET','/api/auth/me')['roles']
    admin.request('PUT',f'/api/admin/participants/{target}/roles/OPERATOR',{'assigned':False},204)
    browser.request('GET','/api/shipments',expected=403)
    admin.request('PUT',f'/api/admin/participants/{target}/status',{'status':'BLOCKED','reason':'Контроль блокировки'},204)
    browser.request('GET','/api/auth/me',expected=401)
    admin.request('PUT',f'/api/admin/participants/{target}/status',{'status':'ACTIVE','reason':'Завершение проверки'},204)
    assert browser.request('GET','/api/auth/me')['id']==target
    admin.request('PUT','/api/admin/participants/10/status',{'status':'BLOCKED','reason':'Последний администратор'},409)
    anonymous=api.Browser()
    anonymous.post('/api/auth/resend',{'email':f'unknown-{uuid4().hex}@example.test'},202)
    user=api.Browser(4)
    assert user.request('GET','/api/categories') and user.request('GET','/api/pickup-points')
    assert isinstance(user.request('GET','/api/exchanges'),list)
    assert isinstance(user.request('GET','/api/items?query=PSP'),list)
    print(f'PASS expiry chain {chain}, role grant/revoke, block/unblock and last admin guard; directory and account routes',flush=True)


def wish_filters():
    items=group(4,True)
    prepare(items)
    source,target=items[:2]
    browser=owner(source)
    path=f"/api/items/{source['id']}/wishes"
    refresh=f"/api/exchanges/candidates/{source['id']}"
    search={'tolerance':20,'maxItems':4}
    browser.post(path,{'categoryId':source['category_id'],'targetItemId':source['id']},400)
    browser.post(path,{'categoryId':source['category_id'],'targetItemId':target['id']},400)
    browser.post(path,{'categoryId':target['category_id'],'minValue':20,'maxValue':10},400)
    browser.post(refresh,{'tolerance':-1},400)
    browser.request('GET',f"/api/exchanges/cycles/{source['id']}?tolerance=-1",expected=400)
    selection=path+'/selection'
    choices=[{'categoryId':row['category_id'],'targetItemId':row['id']} for row in items[1:3]]
    browser.post(selection,{'wishes':[]},400)
    browser.post(selection,{'wishes':choices*3},400)
    browser.post(selection,{'wishes':[choices[0],dict(choices[1],categoryId=source['category_id'])]},400)
    assert not any(w['status']=='ACTIVE' for w in browser.request('GET',f"/api/items/{source['id']}")['wishes'])
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results=list(pool.map(lambda session:session.post(selection,{'wishes':choices},201)['ids'],[browser,owner(source)]))
    assert results[0]==results[1] and len(set(results[0]))==2
    active=[w for w in browser.request('GET',f"/api/items/{source['id']}")['wishes'] if w['status']=='ACTIVE']
    assert len(active)==2 and {w['id'] for w in active}==set(results[0])
    for wid in results[0]: browser.request('DELETE',path+'/'+str(wid),expected=204)
    wrong_condition='NEW' if target['condition']!='NEW' else 'USED'
    soft={'categoryId':target['category_id'],'targetItemId':target['id'],'desiredCondition':wrong_condition}
    wid=browser.post(path,soft,201)['id']
    assert browser.post(refresh,search)['outgoing']==1
    browser.request('DELETE',path+'/'+str(wid),expected=204)
    unsuitable=[
        {'categoryId':target['category_id'],'targetItemId':target['id'],'minValue':target['exchange_value']+1},
        {'categoryId':target['category_id'],'targetItemId':target['id'],'city':'Заведомо отсутствующий город'},
    ]
    for body in unsuitable:
        wid=browser.post(path,body,201)['id']
        assert browser.post(refresh,search)['outgoing']==0,body
        browser.request('DELETE',path+'/'+str(wid),expected=204)
    ids=[browser.post(path,{'categoryId':target['category_id']},201)['id'] for _ in range(5)]
    browser.post(path,{'categoryId':target['category_id']},409)
    browser.request('DELETE',path+'/'+str(ids.pop()),expected=204)
    browser.post(selection,{'wishes':choices},409)
    assert {w['id'] for w in browser.request('GET',f"/api/items/{source['id']}")['wishes']
            if w['status']=='ACTIVE'}==set(ids)
    chosen=browser.post(path,soft,201)['id']
    ids.append(chosen)
    assert browser.post(path,soft,201)['id']==chosen
    browser.post(path,dict(soft,desiredCondition=target['condition']),409)
    browser.post(path,{'categoryId':items[2]['category_id'],'targetItemId':items[2]['id']},409)
    assert {w['id'] for w in browser.request('GET',f"/api/items/{source['id']}")['wishes']
            if w['status']=='ACTIVE'}==set(ids)
    for wid in ids: browser.request('DELETE',path+'/'+str(wid),expected=204)
    other=next(r for r in available() if r['owner_id']!=source['owner_id'] and abs(r['exchange_value']-source['exchange_value'])>20)
    wid=wish(source,other)
    assert browser.post(refresh,search)['outgoing']==0
    browser.request('DELETE',path+'/'+str(wid),expected=204)
    browser.post(path,{'categoryId':target['category_id'],'desiredCondition':target['condition'],
                       'minValue':target['exchange_value'],'maxValue':target['exchange_value'],'city':'Санкт-Петербург'},201)
    for a,b in zip(items[1:],items[2:]+items[:1]): wish(a,b)
    assert browser.post(refresh,search)['outgoing']==1
    assert [r['id'] for r in items] in [r['itemIds'] for r in cycles(items,4)]
    chain=propose(source,4)
    assert_ring(chain,items,4)
    api.Browser(10).post(f'/api/exchanges/{chain}/cancel',{'reason':'Контроль фильтров желаний'})
    print(f'PASS UC-01 wish filters (condition, price, city, wrong target, self, limits); valid ring {chain}',flush=True)


def print_coverage():
    with urlopen(api.BASE+'/v3/api-docs',timeout=10) as response:
        paths=json.load(response)['paths']
    operations={(verb.upper(),pattern) for pattern, methods in paths.items()
                for verb in methods if verb in ('get','post','patch','put','delete')}
    def matches(operation,observed):
        verb,pattern=operation
        parts=re.split(r'(\{[^}]+\})',pattern)
        regex=''.join('[^/]+' if part.startswith('{') else re.escape(part) for part in parts)
        return any(verb==method and re.fullmatch(regex,path) for method,path in observed)
    hits={op for op in operations if matches(op,covered)}
    positive={op for op in operations if matches(op,successful)}
    missing=sorted(operations-hits)
    print(f'OpenAPI: {len(hits)}/{len(operations)} operations exercised; {len(positive)} with successful responses.',flush=True)
    if missing: print('Uncovered: '+str(missing),flush=True)
    return {'operations':len(operations),'exercised':len(hits),'successful':len(positive),'uncovered':missing,
            'covered':sorted(hits),'requests':requests}

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--ui-fixture',type=Path)
    parser.add_argument('--ui-size',type=int,choices=[4,5,6,7,8],default=4)
    parser.add_argument('--ui-mode',choices=['mixed','exact','category','choice'],default='mixed')
    parser.add_argument('--case',choices=['all','exact','category','branch','accounts','legacy','priority','incident','refusal','expiry','filters'],default='all')
    parser.add_argument('--coverage-file',type=Path)
    parser.add_argument('--synthetic',action='store_true',help='Use 07 demo photos for a browser fixture without Avito archives')
    args=parser.parse_args()
    if args.ui_mode=='choice' and not (args.synthetic and args.ui_size==6 and args.ui_fixture):
        parser.error('choice needs --synthetic --ui-size 6 --ui-fixture FILE')
    if args.synthetic:
        if not args.ui_fixture or args.ui_size not in (4,5,6) or (args.ui_mode not in ('exact','choice') and args.ui_size!=5):
            parser.error('--synthetic needs --ui-fixture and either --ui-mode exact --ui-size 4/5/6 or --ui-size 5')
        api.wait_ready()
        items=api.synthetic_group(rows,args.ui_size)
        prepare(items,'demo-catalog-')
        if args.ui_mode=='choice':
            last=items[-1]
            owner(last).request('PUT',f"/api/items/{last['id']}/open-to-offers",{'enabled':True},expected=204)
        args.ui_fixture.write_text(json.dumps(items,ensure_ascii=False))
        print(f'Synthetic UI fixture ready: {[r["id"] for r in items]}')
        return
    api.wait_ready()
    # Test fixture access only; production/demo passwords are untouched.
    db("""UPDATE participants SET password_hash=(SELECT password_hash FROM participants WHERE id=4)
          WHERE email=('demo-' || id || '@example.test') AND status='ACTIVE' AND email_verified""")
    if args.ui_fixture:
        items=group(args.ui_size,args.ui_mode!='exact')
        prepare(items)
        args.ui_fixture.write_text(json.dumps(items,ensure_ascii=False))
        print(f'UI fixture ready: {[r["id"] for r in items]}')
        return
    cases={'exact':exact_six,'category':category_five,'branch':branching,'priority':priority_and_maximum,
           'filters':wish_filters,'incident':incident_and_return,'refusal':refusal_and_storage,'accounts':access_and_accounts,
           'expiry':expiry_and_role_changes,'legacy':api.main}
    actions=cases if args.case=='all' else {args.case:cases[args.case]}
    for name,run in actions.items():
        print(f'=== {name} ===',flush=True)
        run()
    print(f'PASS {requests} successful/expected HTTP requests; {len(covered)} distinct concrete method/path pairs',flush=True)
    coverage=print_coverage()
    if args.coverage_file: args.coverage_file.write_text(json.dumps(coverage,indent=2))
    if args.case=='all': assert not coverage['uncovered'], coverage['uncovered']


if __name__=='__main__':
    main()
