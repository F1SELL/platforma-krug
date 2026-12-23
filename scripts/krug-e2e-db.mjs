import {execFile} from 'node:child_process';
import {promisify} from 'node:util';

const run=promisify(execFile);
const database='krug_avito_e2e';
const host='127.0.0.1';

export class DatabaseCheckError extends Error {}

function check(condition,message) {
  if (!condition) throw new DatabaseCheckError(message);
}
function validId(id) { return Number.isSafeInteger(id) && id>0; }
function fixtures(items) {
  check(Array.isArray(items) && items.length===4 && items.every(i=>i && validId(i.id) && validId(i.owner_id) && validId(i.category_id)),
    'E2E requires four valid items');
  check(new Set(items.map(i=>i.id)).size===4 && new Set(items.map(i=>i.owner_id)).size===4,
    'E2E requires four distinct items and owners');
  return {ids:items.map(i=>i.id).join(','),owners:items.map(i=>i.owner_id).join(',')};
}

// Avoid forwarding psql stderr, SQL text or result values in an exception.
async function read(expression) {
  const port=process.env.PGPORT || '5432';
  check(/^\d+$/.test(port) && Number(port)>0 && Number(port)<=65535,'Invalid PostgreSQL port');
  const env={...process.env,PGHOSTADDR:host,PGOPTIONS:'-c default_transaction_read_only=on -c search_path=pg_catalog,public -c statement_timeout=20000'};
  delete env.PGSERVICE;
  delete env.PGSERVICEFILE;
  const query=`SELECT CASE WHEN current_database()='${database}'
    AND current_setting('transaction_read_only')='on' THEN ${expression} END`;
  let result;
  try {
    const {stdout}=await run('psql',['-X','-qAt','-w','-v','ON_ERROR_STOP=1','-h',host,'-p',port,'-d',database,'-c',query],
      {env,timeout:30000,maxBuffer:1024*1024});
    result=JSON.parse(stdout);
  } catch {
    throw new DatabaseCheckError('Read-only SQL check failed on the isolated E2E database');
  }
  check(result!==null,'Isolated E2E database identity or read-only mode check failed');
  return result;
}

const array=query=>`(SELECT coalesce(json_agg(t),'[]'::json) FROM (${query}) t)`;
const staffPredicate=`p.status='ACTIVE' AND p.email_verified AND EXISTS (
  SELECT 1 FROM participant_roles pr JOIN roles r ON r.id=pr.role_id
  WHERE pr.participant_id=p.id AND r.code=CASE p.id WHEN 8 THEN 'OPERATOR' ELSE 'ADMIN' END)
  AND p.email='demo-' || p.id || '@example.test'`;

export async function preflight() {
  const result=await read(`json_build_object(
    'staff',(SELECT count(*)=2 FROM participants p WHERE p.id IN (8,10) AND ${staffPredicate}),
    'pointIds',(SELECT coalesce(json_agg(id ORDER BY id),'[]'::json) FROM (
      SELECT id FROM pickup_points WHERE status='ACTIVE' ORDER BY id LIMIT 2) p),
    'categoryId',(SELECT min(c.id) FROM categories c WHERE c.is_active
      AND NOT EXISTS(SELECT 1 FROM categories child WHERE child.parent_category_id=c.id)),
    'auditId',(SELECT coalesce(max(id),0) FROM audit_log))`);
  check(result.staff,'E2E staff accounts are unavailable');
  check(result.pointIds.length===2 && result.pointIds.every(validId),'E2E requires two active pickup points');
  check(validId(result.categoryId),'No active leaf category in the E2E catalog');
  check(Number.isSafeInteger(result.auditId) && result.auditId>=0,'Invalid audit baseline');
  return {pointIds:result.pointIds,categoryId:result.categoryId,auditId:result.auditId};
}

export async function assertStaffLogins(auditId) {
  check(Number.isSafeInteger(auditId) && auditId>=0,'Invalid audit baseline');
  const loggedIn=await read(`(SELECT to_json(count(DISTINCT details->>'email')=2) FROM audit_log
    WHERE id>${auditId} AND action_code='LOGIN_SUCCEEDED' AND entity_type='authentication' AND result='SUCCESS'
      AND details->>'email' IN ('demo-8@example.test','demo-10@example.test'))`);
  check(loggedIn,'Browser staff logins are missing from the isolated E2E database');
}

// Each check reads a consistent committed snapshot, even during scheduled matching.
async function state(items,includeSearch=false) {
  const {ids,owners}=fixtures(items);
  const chains=`SELECT DISTINCT chain_id FROM v_chain_links WHERE offered_item_id IN (${ids}) OR desired_item_id IN (${ids})`;
  const matching=includeSearch?`,
    'previewCycle',EXISTS(SELECT 1 FROM find_exchange_cycles(${items[0].id},20,6)
      WHERE item_ids=ARRAY[${ids}]::bigint[]),
    'readyCycle',EXISTS(SELECT 1 FROM krug_search_cycles_impl(${items[0].id},20,6,8,true,true))`:'';
  return read(`json_build_object(
    'items',${array(`SELECT i.id,i.owner_id,i.category_id,i.title,i.condition,i.exchange_value::text,
      i.moderation_status,i.availability_status,p.default_pickup_point_id AS point,
      p.email_verified AND p.status='ACTIVE' AND pp.status='ACTIVE' AND c.is_active
        AND EXISTS(SELECT 1 FROM participant_roles pr JOIN roles r ON r.id=pr.role_id
          WHERE pr.participant_id=p.id AND r.code='PARTICIPANT') AS eligible
      FROM items i JOIN participants p ON p.id=i.owner_id JOIN categories c ON c.id=i.category_id
      LEFT JOIN pickup_points pp ON pp.id=p.default_pickup_point_id WHERE i.id IN (${ids}) ORDER BY i.id`)},
    'wishes',${array(`SELECT id,item_id,category_id,target_item_id,status FROM wishes WHERE item_id IN (${ids}) ORDER BY id`)},
    'chains',${array(`SELECT id,status,completed_at IS NOT NULL AS completed,cancel_reason IS NULL AS uncancelled
      FROM exchange_chains WHERE id IN (${chains}) ORDER BY id`)},
    'links',${array(`SELECT e.chain_id,e.possible_link_id,e.wish_id,e.offered_item_id,e.desired_item_id,
      e.offered_owner_id,e.desired_owner_id,e.offered_value=e.desired_value AS equal_value,
      w.category_id,w.target_item_id FROM v_chain_links e JOIN wishes w ON w.id=e.wish_id
      WHERE e.chain_id IN (${chains}) ORDER BY e.offered_item_id`)},
    'participants',${array(`SELECT participant_id,decision_status,decision_at IS NOT NULL AS decided,
      hold_amount=0 AND hold_status='NOT_REQUIRED' AS no_hold FROM chain_participants WHERE chain_id IN (${chains}) ORDER BY participant_id`)},
    'reservations',${array(`SELECT item_id,chain_id,possible_link_id FROM item_reservations
      WHERE item_id IN (${ids}) OR chain_id IN (${chains}) ORDER BY item_id`)},
    'transfers',${array(`SELECT t.item_id,t.sender_id,t.recipient_id,t.possible_link_id,
      t.source_pickup_point_id,t.destination_pickup_point_id,t.shipment_id,
      t.delivery_status='RECEIVED' AND t.handover_result='ACCEPTED' AND t.received_at IS NOT NULL
        AND t.final_outcome='COMPLETED' AND NOT t.return_required AND t.storage_fee_due=0
        AND t.delivery_code_hash IS NULL AND t.code_expires_at IS NULL AS issued,
      s.status='ARRIVED' AND s.departed_at IS NOT NULL AND s.arrived_at IS NOT NULL
        AND s.from_pickup_point_id=t.source_pickup_point_id AND s.to_pickup_point_id=t.destination_pickup_point_id AS arrived,
      EXISTS(SELECT 1 FROM link_intake_records a JOIN items i ON i.id=t.item_id WHERE a.transfer_id=t.id
        AND a.operator_id=8 AND a.outcome='ACCEPTED' AND a.observed_condition=i.condition) AS intake
      FROM transfers t LEFT JOIN shipments s ON s.id=t.shipment_id WHERE t.chain_id IN (${chains}) ORDER BY t.item_id`)},
    'accounts',${array(`SELECT a.id,a.participant_id,a.account_type,a.status,a.balance::text,a.reserved_balance::text,
      (SELECT count(*) FROM ledger_entries le WHERE le.account_id=a.id) AS ledger_count
      FROM accounts a WHERE a.participant_id IN (${owners}) OR a.account_type='FUND' ORDER BY a.id`)},
    'chainLedger',(SELECT count(*) FROM ledger_entries WHERE chain_id IN (${chains}))${matching})`);
}

function checkItems(items,s,status) {
  check(s.items.length===4 && items.every(item=>s.items.some(row=>row.id===item.id && row.owner_id===item.owner_id
    && row.category_id===item.category_id && row.title===item.title && row.condition===item.condition
    && row.moderation_status==='APPROVED' && row.availability_status===status)),
  'Unexpected item identity or publication status');
  check(new Set(s.items.map(i=>i.exchange_value)).size===1,'The four items must have equal exchange values');
}
function exactWish(w,source,target) {
  return w.item_id===source.id && w.category_id===target.category_id && w.target_item_id===target.id;
}
function checkNewAccounts(items,s) {
  check(s.accounts.length===5 && items.every(i=>s.accounts.some(a=>a.participant_id===i.owner_id && a.account_type==='PARTICIPANT'
    && a.status==='ACTIVE' && a.balance==='0.00' && a.reserved_balance==='0.00' && a.ledger_count===0))
    && s.accounts.some(a=>a.account_type==='FUND' && a.status==='ACTIVE'),'Unexpected account baseline for newly registered participants');
}

export async function beforeChoice(items) {
  const s=await state(items,true);
  checkItems(items,s,'AVAILABLE');
  check(s.items.every(i=>i.eligible && validId(i.point)),'Fixture owners or pickup points are unavailable');
  const points=items.map(i=>s.items.find(row=>row.id===i.id).point);
  check(points[0]===points[2] && points[1]===points[3] && points[0]!==points[1],
    'The four participants must alternate between two pickup points');
  const active=s.wishes.filter(w=>w.status==='ACTIVE');
  const explicit=active.filter(w=>w.category_id!==null);
  check(explicit.length===3 && items.slice(0,3).every((item,i)=>explicit.some(w=>exactWish(w,item,items[i+1]))),
    'Expected three exact wishes, with the final explicit wish still missing');
  check(active.some(w=>w.item_id===items[3].id && w.category_id===null && w.target_item_id===null),
    'The fourth participant must be open to offers');
  check(s.chains.length===0 && s.reservations.length===0,'An exchange was published or reserved before the explicit choice');
  check(s.previewCycle===true,'The directed four-item ring is missing from preview search');
  check(s.readyCycle===false,'Automatic matching found a ready chain before the explicit choice');
  checkNewAccounts(items,s);
  return {points,accounts:s.accounts};
}

function checkRing(items,s,status,decision) {
  check(s.chains.length===1 && validId(s.chains[0].id) && s.chains[0].status===status && s.chains[0].uncancelled,
    'Unexpected chain count or status for the four items');
  check(s.links.length===4 && items.every((source,i)=>{
    const target=items[(i+1)%4];
    return s.links.some(l=>l.offered_item_id===source.id && l.desired_item_id===target.id
      && l.offered_owner_id===source.owner_id && l.desired_owner_id===target.owner_id
      && l.category_id===target.category_id && l.target_item_id===target.id && l.equal_value);
  }),'Scheduled chain does not match the directed four-item ring');
  check(s.participants.length===4 && items.every(i=>s.participants.some(p=>p.participant_id===i.owner_id
    && p.decision_status===decision && p.decided===(decision==='ACCEPTED') && p.no_hold)),
  'Unexpected participant decisions or holds');
  return s.chains[0].id;
}

export async function pendingChain(items) {
  const s=await state(items);
  checkItems(items,s,'AVAILABLE');
  const explicit=s.wishes.filter(w=>w.status==='ACTIVE' && w.category_id!==null);
  check(explicit.length===4 && items.every((item,i)=>explicit.some(w=>exactWish(w,item,items[(i+1)%4]))),
    'The four explicit wishes were not saved');
  if (s.chains.length===0) {
    check(s.reservations.length===0,'Reservations exist without a chain');
    return null;
  }
  const chain=checkRing(items,s,'AWAITING_CONFIRMATION','PENDING');
  check(!s.chains[0].completed && s.transfers.length===0,'Pending chain has already begun execution');
  check(s.reservations.length===4 && s.links.every(l=>s.reservations.some(r=>r.item_id===l.desired_item_id
    && r.chain_id===chain && r.possible_link_id===l.possible_link_id)),'The pending chain does not reserve all four linked items');
  checkNewAccounts(items,s);
  check(s.chainLedger===0,'Equal-value proposal created unexpected ledger entries');
  return chain;
}

export async function assertCompleted(items,chain,snapshot) {
  check(validId(chain) && Array.isArray(snapshot?.points) && snapshot.points.length===4 && Array.isArray(snapshot.accounts),
    'Invalid completed-exchange check baseline');
  const s=await state(items);
  check(checkRing(items,s,'COMPLETED','ACCEPTED')===chain && s.chains[0].completed,'The expected chain was not closed');
  checkItems(items,s,'ARCHIVED');
  check(s.reservations.length===0,'Closed exchange left item reservations');
  check(s.wishes.filter(w=>w.status==='FULFILLED').length===4 && s.links.every(l=>s.wishes.some(w=>w.id===l.wish_id && w.status==='FULFILLED'))
    && s.wishes.every(w=>w.status!=='ACTIVE'),'Closure did not fulfill the selected wishes and cancel the remaining active wishes');
  check(s.transfers.length===4 && s.links.every(l=>{
    const sender=items.findIndex(i=>i.id===l.desired_item_id);
    const recipient=items.findIndex(i=>i.id===l.offered_item_id);
    return s.transfers.some(t=>t.possible_link_id===l.possible_link_id && t.item_id===l.desired_item_id
      && t.sender_id===l.desired_owner_id && t.recipient_id===l.offered_owner_id
      && t.source_pickup_point_id===snapshot.points[sender] && t.destination_pickup_point_id===snapshot.points[recipient]
      && t.issued && t.arrived && t.intake);
  }),'Expected four inspected, transported and issued transfers with the original pickup points');
  check(JSON.stringify(s.accounts)===JSON.stringify(snapshot.accounts) && s.chainLedger===0,
    'Equal-value exchange changed balances, holds or ledger entries');
}
