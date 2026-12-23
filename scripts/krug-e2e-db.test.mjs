import assert from 'node:assert/strict';
import {mkdtemp,rm,writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {test} from 'node:test';
import {DatabaseCheckError,preflight,assertStaffLogins,beforeChoice,pendingChain,assertCompleted} from './krug-e2e-db.mjs';

// A fake psql checks connection isolation and returns synthetic committed snapshots.
// The tests cannot connect to PostgreSQL because PATH contains only this executable.
test('isolated read-only SQL checks and lifecycle assertions',async()=>{
  const dir=await mkdtemp(join(tmpdir(),'krug-e2e-sql-test-'));
  const keys=['PATH','PGPORT','PGHOSTADDR','PGSERVICE','PGSERVICEFILE','PGOPTIONS','FAKE_RESULT','FAKE_FAILURE','FAKE_SEARCH'];
  const original=Object.fromEntries(keys.map(k=>[k,process.env[k]]));
  try {
    await writeFile(join(dir,'psql'),String.raw`#!${process.execPath}
const assert=require('node:assert/strict');
const args=process.argv.slice(2);
assert.equal(args[args.indexOf('-h')+1],'127.0.0.1');
assert.equal(args[args.indexOf('-d')+1],'krug_avito_e2e');
assert.equal(args[args.indexOf('-p')+1],'5433');
assert(args.includes('-X') && args.includes('-w') && args.includes('ON_ERROR_STOP=1'));
assert.equal(process.env.PGHOSTADDR,'127.0.0.1');
assert.equal(process.env.PGSERVICE,undefined);
assert.equal(process.env.PGSERVICEFILE,undefined);
assert.match(process.env.PGOPTIONS,/default_transaction_read_only=on/);
const query=args[args.indexOf('-c')+1];
assert.match(query,/current_database\(\)='krug_avito_e2e'/);
assert.doesNotMatch(query,/inet_server_addr/);
assert.match(query,/current_setting\('transaction_read_only'\)='on'/);
const search=process.env.FAKE_SEARCH==='1';
assert.equal(query.includes('find_exchange_cycles'),search);
assert.equal(query.includes('krug_search_cycles_impl'),search);
if(search) {
  assert.match(query,/EXISTS\(SELECT 1 FROM find_exchange_cycles\(1,20,6\)\s+WHERE item_ids=ARRAY\[1,2,3,4\]::bigint\[\]\)/);
  assert.match(query,/EXISTS\(SELECT 1 FROM krug_search_cycles_impl\(1,20,6,8,true,true\)\)/);
}
if(process.env.FAKE_FAILURE){process.stderr.write('synthetic sensitive stderr');process.exit(1);}
process.stdout.write(process.env.FAKE_RESULT);
`,{mode:0o700});
    Object.assign(process.env,{PATH:dir,PGPORT:'5433',PGHOSTADDR:'192.0.2.1',PGSERVICE:'ignored',
      PGSERVICEFILE:'ignored',PGOPTIONS:'-c default_transaction_read_only=off'});
    delete process.env.FAKE_FAILURE;
    const reply=(value,search=false)=>Object.assign(process.env,{FAKE_RESULT:JSON.stringify(value),FAKE_SEARCH:search?'1':'0'});
    reply({staff:true,pointIds:[1,2],categoryId:3,auditId:10});
    assert.deepEqual(await preflight(),{pointIds:[1,2],categoryId:3,auditId:10});
    reply(true);
    await assertStaffLogins(10);
    reply(false);
    await assert.rejects(assertStaffLogins(10),/staff logins are missing/);
    await assert.rejects(assertStaffLogins('10; SELECT 1'),/Invalid audit baseline/);

    const items=[1,2,3,4].map(id=>({id,owner_id:id+20,category_id:3,title:'Fixture '+id,condition:'GOOD'}));
    const target=i=>items[(i+1)%4];
    const wishes=items.map((item,i)=>({id:i+40,item_id:item.id,category_id:3,target_item_id:target(i).id,status:'ACTIVE'}));
    const marker={id:44,item_id:4,category_id:null,target_item_id:null,status:'ACTIVE'};
    const accounts=[...items.map((item,i)=>({id:i+100,participant_id:item.owner_id,account_type:'PARTICIPANT',
      status:'ACTIVE',balance:'0.00',reserved_balance:'0.00',ledger_count:0})),
      {id:105,participant_id:null,account_type:'FUND',status:'ACTIVE',balance:'10.00',reserved_balance:'0.00',ledger_count:0}];
    const s={items:items.map((item,i)=>({...item,moderation_status:'APPROVED',availability_status:'AVAILABLE',
      exchange_value:'10.00',point:1+i%2,eligible:true})),accounts,wishes:[...wishes.slice(0,3),marker],
      chains:[],links:[],participants:[],reservations:[],transfers:[],chainLedger:0,previewCycle:true,readyCycle:false};
    reply(s,true);
    const baseline=await beforeChoice(items);
    reply({...s,previewCycle:false},true);
    await assert.rejects(beforeChoice(items),/missing from preview search/);
    reply({...s,readyCycle:true},true);
    await assert.rejects(beforeChoice(items),/found a ready chain before the explicit choice/);
    s.wishes=[...wishes,marker];
    reply(s);
    assert.equal(await pendingChain(items),null);
    reply(s,true);
    await assert.rejects(beforeChoice(items),/three exact wishes/);
    s.chains=[{id:7,status:'AWAITING_CONFIRMATION',completed:false,uncancelled:true}];
    s.links=items.map((item,i)=>({chain_id:7,possible_link_id:i+50,wish_id:wishes[i].id,
      offered_item_id:item.id,desired_item_id:target(i).id,offered_owner_id:item.owner_id,
      desired_owner_id:target(i).owner_id,category_id:3,target_item_id:target(i).id,equal_value:true}));
    s.participants=items.map(item=>({participant_id:item.owner_id,decision_status:'PENDING',decided:false,no_hold:true}));
    s.reservations=s.links.map(l=>({chain_id:7,item_id:l.desired_item_id,possible_link_id:l.possible_link_id}));
    reply(s);
    assert.equal(await pendingChain(items),7);
    reply({...s,reservations:s.reservations.slice(1)});
    await assert.rejects(pendingChain(items),/reserve all four/);
    reply({...s,links:s.links.map(l=>({...l,desired_item_id:l.offered_item_id}))});
    await assert.rejects(pendingChain(items),/directed four-item ring/);

    s.chains=[{...s.chains[0],status:'COMPLETED',completed:true}];
    s.participants=s.participants.map(p=>({...p,decision_status:'ACCEPTED',decided:true}));
    s.reservations=[];
    s.items=s.items.map(i=>({...i,availability_status:'ARCHIVED'}));
    s.wishes=s.wishes.map(w=>({...w,status:w.category_id===null?'CANCELLED':'FULFILLED'}));
    s.transfers=s.links.map((l,i)=>({possible_link_id:l.possible_link_id,item_id:l.desired_item_id,
      sender_id:l.desired_owner_id,recipient_id:l.offered_owner_id,source_pickup_point_id:1+(i+1)%2,
      destination_pickup_point_id:1+i%2,issued:true,arrived:true,intake:true}));
    reply(s);
    await assertCompleted(items,7,baseline);
    reply({...s,transfers:s.transfers.map(t=>({...t,issued:false}))});
    await assert.rejects(assertCompleted(items,7,baseline),/inspected, transported and issued/);
    reply({...s,chainLedger:1});
    await assert.rejects(assertCompleted(items,7,baseline),/changed balances, holds or ledger/);
    process.env.FAKE_FAILURE='1';
    await assert.rejects(preflight(),{constructor:DatabaseCheckError,message:'Read-only SQL check failed on the isolated E2E database'});
  } finally {
    for (const [k,v] of Object.entries(original)) {
      if (v===undefined) delete process.env[k];
      else process.env[k]=v;
    }
    await rm(dir,{recursive:true,force:true});
  }
});
