#!/usr/bin/env python3
"""Exercise scheduled matching, expiry, storage and appeals in a dedicated local DB."""
import argparse
import collections
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import time

spec=importlib.util.spec_from_file_location('accepted_api',Path(__file__).with_name('test-accepted-api.py'))
api=importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
DB=os.environ.get('KRUG_TEST_DATABASE','krug_avito_maintenance')
if DB!='krug_avito_maintenance' or api.BASE!='http://127.0.0.1:18082':
    raise SystemExit('This test requires the maintenance-only database and port 18082.')


def sql(query):
    return subprocess.check_output(['psql','-X','-qAt','-v','ON_ERROR_STOP=1','-d',DB,'-c',query],text=True).strip()


def rows(query):
    return json.loads(sql("SELECT coalesce(json_agg(t),'[]') FROM ("+query+") t"))


def eventually(check, timeout=90):
    deadline=time.monotonic()+timeout
    while time.monotonic()<deadline:
        value=check()
        if value:
            return value
        time.sleep(0.5)
    raise AssertionError('Background job did not reach the expected state')


def avito_group():
    available=rows("""SELECT i.id,i.owner_id,i.category_id,i.condition,i.exchange_value,i.title
        FROM items i JOIN participants p ON p.id=i.owner_id
        WHERE i.id BETWEEN 2800 AND 4000 AND i.availability_status='AVAILABLE'
        AND i.moderation_status='APPROVED' AND p.status='ACTIVE' AND p.email_verified
        AND NOT EXISTS(SELECT 1 FROM item_reservations ir WHERE ir.item_id=i.id)
        AND EXISTS(SELECT 1 FROM photos p WHERE p.item_id=i.id AND p.file_name LIKE 'avito-%')
        ORDER BY i.id""")
    groups=collections.defaultdict(list)
    for row in available: groups[row['exchange_value']//20].append(row)
    for _,bucket in sorted(groups.items(),key=lambda x:-len(x[1])):
        items=[]
        for row in bucket:
            if row['owner_id'] not in {i['owner_id'] for i in items}: items.append(row)
            if len(items)==4: break
        if len(items)==4: break
    else: raise AssertionError('No four-item fixture')
    return items


def prepare_overlapping_rings():
    # IDs below 101 put the competing rings on the first cold-start scan.
    # The mixed pair 16/17 has a separate value band and no explicit return wish.
    sql("""BEGIN;
        INSERT INTO items(id,owner_id,category_id,title,condition,declared_value,moderation_status,availability_status)
        SELECT id,owner_id,11,'Проверка подбора ' || id,'GOOD',
               CASE WHEN id IN (16,17) THEN 81000000 ELSE 82000000 END,'APPROVED','AVAILABLE'
        FROM (VALUES (11,4),(12,5),(13,6),(14,7),(15,1),(16,2),(17,3),(18,2)) fixture(id,owner_id);
        INSERT INTO wishes(item_id,category_id,target_item_id,status)
        VALUES (11,11,12,'ACTIVE'),(12,11,11,'ACTIVE'),
               (11,11,13,'ACTIVE'),(13,11,14,'ACTIVE'),(14,11,11,'ACTIVE'),
               (12,11,15,'ACTIVE'),(15,11,12,'ACTIVE'),
               (13,11,18,'ACTIVE'),(18,11,13,'ACTIVE'),
               (16,11,17,'ACTIVE'),(17,NULL,NULL,'ACTIVE');
        COMMIT;""")


def check_overlapping_rings():
    def reserved():
        return {tuple(row['items']):row['chain_id'] for row in rows("""
            SELECT chain_id,array_agg(item_id ORDER BY item_id) AS items
            FROM item_reservations WHERE item_id BETWEEN 11 AND 18 GROUP BY chain_id""")}

    eventually(lambda:len(reserved())>=2)
    before=reserved()
    assert set(before)=={(11,13,14),(12,15)},before
    declined=before[(11,13,14)]
    independent=before[(12,15)]
    assert api.Browser(4).post(f'/api/exchanges/{declined}/decision',{'accepted':False})['status']=='CANCELLED'
    eventually(lambda:(13,18) in reserved())
    after=reserved()
    assert set(after)=={(12,15),(13,18)} and after[(12,15)]==independent,after
    assert sql(f"SELECT count(*) FROM item_reservations WHERE chain_id={declined}")=='0'
    # The second chain still accepts decisions under its original ID.
    assert api.Browser(5).post(f'/api/exchanges/{independent}/decision',{'accepted':True})['status']=='AWAITING_CONFIRMATION'
    assert not sql('SELECT propose_exchange(16,20,6)')
    print('PASS cold-start matching, independent reservations, rejection and alternative, open link blocked',flush=True)


def prepare(path, synthetic):
    items=api.synthetic_group(rows,4) if synthetic else avito_group()
    ids=','.join(str(r['id']) for r in items)
    # Keep the incomplete ring closed to other offers until all explicit wishes exist.
    sql(f"UPDATE wishes SET status='CANCELLED' WHERE item_id IN ({ids}) AND status='ACTIVE'")
    for n,row in enumerate(items):
        sql(f"""UPDATE participants SET password_hash=(SELECT password_hash FROM participants WHERE id=4),
                default_pickup_point_id={1 if n<2 else 2} WHERE id={row['owner_id']}""")
    due=rows("SELECT id FROM exchange_chains WHERE status='AWAITING_CONFIRMATION' AND confirmation_deadline<now() ORDER BY confirmation_deadline,id LIMIT 1")
    if not due:
        # A freshly generated dataset has no overdue offers. The four control
        # items have fixed owners and wishes and no competing prices/categories.
        expiring=sql("SELECT propose_exchange(104,20,4,interval '1 second')")
        assert expiring, 'Use a fresh dedicated copy with the control ring 104–107'
        due=[{'id':int(expiring)}]
        eventually(lambda:sql(f"SELECT confirmation_deadline<now() FROM exchange_chains WHERE id={int(expiring)}")=='t',10)
    # No in-memory event exists for the original control pair on startup.
    assert sql("SELECT count(*) FROM item_reservations WHERE item_id IN (101,102,103)")=='0'
    recovery=[101,102]
    if synthetic:
        # Item 101 is scanned first but its wish for 102 is newer than 103's.
        # Both 101 and 103 fit 102's explicit category. The earlier request wins.
        prepare_overlapping_rings()
        sql("""BEGIN;
            UPDATE wishes SET status='CANCELLED' WHERE item_id IN (101,102) AND status='ACTIVE';
            INSERT INTO wishes(item_id,category_id,target_item_id,status)
            VALUES (101,12,102,'ACTIVE'),(101,125,NULL,'ACTIVE'),(102,11,NULL,'ACTIVE');
            COMMIT;""")
        recovery=[102,103]
    path.write_text(json.dumps({'items':items,'expired':due[0]['id'],'recovery':recovery,'synthetic':synthetic},ensure_ascii=False))


def run(path):
    fixture=json.loads(path.read_text())
    items=fixture['items']
    api.wait_ready()
    for i,source in enumerate(items):
        target=items[(i+1)%4]
        api.Browser(source['owner_id']).post(f"/api/items/{source['id']}/wishes",
            {'categoryId':target['category_id'],'targetItemId':target['id']},201)
    item_ids=','.join(str(r['id']) for r in items)
    def proposed():
        candidates=rows(f"""SELECT c.id FROM exchange_chains c JOIN v_chain_links l ON l.chain_id=c.id
            WHERE c.status='AWAITING_CONFIRMATION' GROUP BY c.id HAVING count(*)=4
            AND count(*) FILTER(WHERE l.offered_item_id IN ({item_ids}))=4 ORDER BY c.id DESC LIMIT 1""")
        return candidates[0]['id'] if candidates else None
    chain=eventually(proposed)
    recovery=','.join(str(int(item)) for item in fixture.get('recovery',[101,102]))
    eventually(lambda:sql(f"SELECT count(*) FROM item_reservations WHERE item_id IN ({recovery})")=='2',180)
    assert sql(f"SELECT count(DISTINCT chain_id) FROM item_reservations WHERE item_id IN ({recovery})")=='1'
    expired=fixture['expired']
    eventually(lambda:sql(f"SELECT status='CANCELLED' AND NOT EXISTS(SELECT 1 FROM item_reservations WHERE chain_id={expired}) FROM exchange_chains WHERE id={expired}")=='t')
    if fixture.get('synthetic'):
        check_overlapping_rings()
    print(f'PASS automatic matching without calling proposals: 4-item chain {chain}; expired proposal {expired} released',flush=True)
    admin,operator,arbiter=map(api.Browser,(10,8,9))
    for row in items: api.Browser(row['owner_id']).post(f'/api/exchanges/{chain}/decision',{'accepted':True})
    state=admin.request('GET',f'/api/exchanges/{chain}')
    assert state['chain']['status']=='CONFIRMED' and len(state['transfers'])==4
    transfers=state['transfers']
    routes=collections.defaultdict(list)
    for t in transfers:
        operator.post(f"/api/transfers/{t['id']}/intake",
                      {'condition':next(i['condition'] for i in items if i['id']==t['item_id']),'accepted':True},204)
        routes[t['source_pickup_point_id'],t['destination_pickup_point_id']].append(t['id'])
    assert any(a==b for a,b in routes) and any(a!=b for a,b in routes)
    for (a,b),ids in routes.items():
        if a==b: continue
        shipment=operator.post('/api/shipments',{'origin':a,'destination':b,'transferIds':ids},201)['id']
        operator.post(f'/api/shipments/{shipment}/status',{'status':'IN_TRANSIT'},204)
        operator.post(f'/api/shipments/{shipment}/status',{'status':'ARRIVED'},204)
    same=next(t for t in transfers if t['source_pickup_point_id']==t['destination_pickup_point_id'])
    cross=next(t for t in transfers if t['source_pickup_point_id']!=t['destination_pickup_point_id'])
    charge_ids=f"{same['id']},{cross['id']}"
    sql(f"UPDATE transfers SET storage_charged_until=now()-interval '49 hours' WHERE id IN ({charge_ids})")
    def charged():
        fees=rows(f"""SELECT t.id,t.storage_fee_due,p.storage_fee_per_day
                       FROM transfers t JOIN pickup_points p ON p.id=t.destination_pickup_point_id
                       WHERE t.id IN ({charge_ids})""")
        return fees if all(t['storage_fee_due']==2*t['storage_fee_per_day'] for t in fees) else None
    fees=eventually(charged,30)
    time.sleep(6)
    assert charged()==fees, 'Charge must not be repeated in the same period'
    for t in (same,cross):
        api.Browser(t['recipient_id']).post(f"/api/transfers/{t['id']}/storage-payment")
    print(f'PASS scheduled storage for same-point and shipped items, two days each, no repeated charge: {fees}',flush=True)
    for t in transfers:
        code=api.Browser(t['recipient_id']).post(f"/api/transfers/{t['id']}/code")['code']
        operator.post(f"/api/transfers/{t['id']}/handover",{'code':code,'accepted':True})
    admin.post(f'/api/exchanges/{chain}/complete',expected=204)
    member=api.Browser(items[0]['owner_id'])
    claim=member.post('/api/disputes',{'chainId':chain,'type':'CLAIM','reason':'Проверка срока апелляции'},201)['id']
    admin.post(f'/api/disputes/{claim}/assign',{'arbiterId':9},204)
    arbiter.post(f'/api/disputes/{claim}/resolve',{'outcome':'COMPENSATE','compensation':2,'explanation':'Контроль срока'},204)
    appeal=member.post(f'/api/disputes/{claim}/appeal',{'reason':'Контроль истечения срока'},201)['id']
    sql(f"UPDATE disputes SET opened_at=now()-interval '4 days' WHERE id={appeal}")
    eventually(lambda:sql(f"SELECT status='CANCELLED' AND outcome='UPHOLD' FROM disputes WHERE id={appeal}")=='t',30)
    old=member.request('GET','/api/account')['account']['balance']
    admin.post(f'/api/disputes/{claim}/settle',expected=204)
    assert member.request('GET','/api/account')['account']['balance']==old+2
    assert admin.post('/api/admin/reconciliation')['ok']
    assert int(sql("SELECT count(*) FROM audit_log WHERE action_code='RECONCILIATION' AND participant_id IS NULL"))>0
    print(f'PASS daily appeal expiry, compensation, reconciliation; actual chain {chain} completed',flush=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('fixture',type=Path)
    parser.add_argument('--prepare',action='store_true')
    parser.add_argument('--synthetic',action='store_true',help='Use the four-item 07 fixture on a fresh synthetic copy')
    args=parser.parse_args()
    if args.prepare:
        prepare(args.fixture, args.synthetic)
    elif args.synthetic:
        parser.error('--synthetic is an option for --prepare')
    else:
        run(args.fixture)
