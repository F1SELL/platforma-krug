import assert from 'node:assert/strict';
import {test} from 'node:test';
import {checkConfig,checkRoutes,examples,verificationLink} from './krug-e2e.mjs';

const base='http://127.0.0.1:18083';

test('full mode requires its own application, database and local inbox',()=>{
  const env={KRUG_TEST_URL:base,KRUG_TEST_DATABASE:'krug_avito_e2e',KRUG_DEMO_PASSWORD:true};
  checkConfig(env);
  for (const change of [
    {KRUG_TEST_URL:undefined},{KRUG_TEST_URL:'http://127.0.0.1:18081'},
    {KRUG_TEST_DATABASE:'krug_avito_demo'},{KRUG_TEST_DATABASE:undefined},
    {KRUG_TEST_MAIL:'https://example.test'},{KRUG_DEMO_PASSWORD:undefined},{KRUG_UI_DECISION:'decline'}
  ]) assert.throws(()=>checkConfig({...env,...change}));
});

test('confirmation accepts only a complete local link in the mail body',()=>{
  const path='/verify?token='+'a'.repeat(64);
  assert(verificationLink('КРУГ\r\n\r\n'+base+path+'\r\n')===base+path);
  for (const link of ['https://example.test'+path,base+path+'&next=other',base+path.slice(0,-1),base+'/login'])
    assert.throws(()=>verificationLink(link),/verification link/);
});

test('the four existing sample photos can be uploaded without an Avito archive',async()=>{
  const photos=await examples();
  assert.equal(new Set(photos.map(p=>p.title)).size,4);
  for (const {buffer} of photos) {
    assert.equal(buffer.readUInt16BE(),0xffd8);
    assert.equal(buffer.readUInt16BE(buffer.length-2),0xffd9);
    assert(buffer.length>100 && buffer.length<8*1024*1024);
  }
});

test('each item goes to the owner who requested it, even with unordered transfer rows',()=>{
  const items=[51,27,84,66].map((owner_id,i)=>({owner_id,id:i+100,point:i%2+1}));
  const transfers=items.map((item,i)=>({
    item_id:item.id,sender_id:item.owner_id,recipient_id:items[(i+3)%4].owner_id,
    source_pickup_point_id:item.point,destination_pickup_point_id:3-item.point
  })).reverse();
  checkRoutes(items,transfers);
  assert.throws(()=>checkRoutes(items,transfers.slice(1)));
  const wrong=patch=>[{...transfers[0],...patch},...transfers.slice(1)];
  assert.throws(()=>checkRoutes(items,wrong({recipient_id:items[0].owner_id})));
  assert.throws(()=>checkRoutes(items,wrong({destination_pickup_point_id:items[3].point})));
});
