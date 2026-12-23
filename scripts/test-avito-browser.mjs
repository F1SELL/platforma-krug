/** Browser E2E: independently log in as each owner, operator and admin. */
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import {createRequire} from 'node:module';
const mode=process.env.KRUG_UI_MODE||'mixed';
assert(['mixed','exact','category','choice','full'].includes(mode));
const full=mode==='full' ? await import('./krug-e2e.mjs') : null;
const base = process.env.KRUG_TEST_URL || 'http://127.0.0.1:18081';
if (full) {
  full.checkConfig(process.env);
  assert(!process.argv[2],'Full mode registers its own participants and takes no fixture');
} else if (base !== 'http://127.0.0.1:18081') throw new Error('Use isolated Avito test application');
const fixture=full ? null : JSON.parse(await fs.readFile(process.argv[2],'utf8'));
if (!full) assert(fixture.length>=4 && fixture.length<=8);
const decision=process.env.KRUG_UI_DECISION||'accept';
assert(['accept','decline'].includes(decision));
const require = createRequire(import.meta.url);
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const password = process.env.KRUG_DEMO_PASSWORD || 'Krug-demo-2026!';
const browser = await chromium.launch({headless:true,
  ...(process.env.CHROME_EXECUTABLE ? {executablePath:process.env.CHROME_EXECUTABLE} : {})});
const pages = new Map();
const errors = [];
let navigation=0;

function escapeRegex(value) {return value.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');}

async function newPage() {
  const context = await browser.newContext({viewport:{width:1440,height:1000}});
  if (full) await context.route('**/*',route=>{
    const url=new URL(route.request().url());
    return url.origin===base ? route.continue() : route.abort();
  });
  const page = await context.newPage();
  page.on('pageerror', error => errors.push(full?'Browser script error':error.message));
  page.setDefaultTimeout(20000);
  return page;
}

async function signIn(page,email,secret) {
  await page.getByLabel('Электронная почта').fill(email);
  await page.getByLabel('Пароль').fill(secret);
  await page.getByRole('button',{name:'Войти',exact:true}).click();
  await page.getByRole('navigation',{name:'Разделы'}).waitFor();
}

async function login(id) {
  if (pages.has(id)) return pages.get(id);
  if (full) assert([8,10].includes(id),'Missing registered participant session');
  const page=await newPage();
  await page.goto(base+'/login');
  await signIn(page,'demo-'+id+'@example.test',password);
  pages.set(id,page);
  return page;
}

async function go(page, hash, heading) {
  await page.goto(base+'/?browserTest='+ (++navigation) +'#'+hash);
  await page.getByRole('heading',{name:heading,exact:true}).first().waitFor();
}
async function postUI(page, path, button, status=200) {
  const [response]=await Promise.all([
    page.waitForResponse(r=>r.request().method()==='POST' && new URL(r.url()).pathname===path),
    button.click()
  ]);
  if (response.status()!==status) {
    const message=path+' returned '+response.status()+', expected '+status;
    if (full) throw new full.FlowError(message);
    throw new Error(message);
  }
  return status===204 ? null : await response.json();
}
async function openItem(page, item, section) {
  await go(page,section,{mine:'Мои вещи',catalog:'Каталог',moderation:'Модерация'}[section]);
  await page.getByLabel('Поиск по названию и описанию').fill(item.title);
  const search=page.waitForResponse(r=>new URL(r.url()).pathname==='/api/items/search'&&new URL(r.url()).searchParams.get('query')===item.title.trim());
  await page.getByRole('button',{name:'Найти вещи'}).click();
  assert.equal((await search).status(),200);
  const card = page.locator('article').filter({has:page.getByRole('heading',{name:item.title,exact:true})});
  await card.first().waitFor();
  const dialog=page.getByRole('dialog',{name:'Карточка вещи'});
  for (let index=0;index<await card.count();index++) {
    const detail=page.waitForResponse(r=>/^\/api\/items\/\d+$/.test(new URL(r.url()).pathname));
    await card.nth(index).getByRole('button').click();
    const response=await detail;
    assert.equal(response.status(),200);
    const {item:opened}=await response.json();
    await dialog.getByRole('heading',{name:opened.title,exact:true}).waitFor();
    if (opened.id===item.id) {
      await dialog.locator('img').first().waitFor();
      await dialog.locator('img').first().evaluate(img => img.decode());
      return dialog;
    }
    await dialog.getByRole('button',{name:'Закрыть карточку'}).click();
  }
  throw new Error('Card not found in results: '+item.id);
}
async function saveWish(source,target,exact) {
  const page=await login(source.owner_id);
  const dialog=await openItem(page,exact?target:source,exact?'catalog':'mine');
  if (exact) {
    await dialog.locator('summary').filter({hasText:'Хочу именно эту вещь'}).click();
    await dialog.getByLabel('Что готовы отдать').selectOption(String(source.id));
  } else {
    await dialog.locator('summary').filter({hasText:'Желания для этой вещи'}).click();
    await dialog.getByRole('button',{name:'Добавить желание',exact:true}).click();
    await dialog.getByLabel('Желаемая категория').selectOption(String(target.category_id));
    assert.equal(await dialog.getByLabel('Номер конкретной вещи').count(),0);
  }
  await postUI(page,'/api/items/'+source.id+'/wishes',dialog.getByRole('button',{name:'Сохранить желание'}),201);
  await dialog.getByRole('status').filter({hasText:'Желание сохранено'}).waitFor();
}
async function chooseFromPreview(source,target,items) {
  const page=await login(source.owner_id);
  const dialog=await openItem(page,source,'mine');
  const pick=dialog.getByRole('checkbox',{name:'Выбрать «'+target.title+'»',exact:true});
  await pick.waitFor();
  const snapshot=full ? await full.observeOpenChoice(items) : null;
  await pick.check();
  const itemPath='/api/items/'+source.id;
  const before=await (await page.request.get(base+itemPath)).json();
  assert.equal(before.item.reserved,false);
  assert(!before.wishes.some(w=>w.status==='ACTIVE'));
  const result=await postUI(page,itemPath+'/wishes/selection',dialog.getByRole('button',{name:'Добавить выбранное желание',exact:true}),201);
  await dialog.getByRole('status').filter({hasText:'Желание сохранено'}).waitFor();
  const after=await (await page.request.get(base+itemPath)).json();
  const active=after.wishes.filter(w=>w.status==='ACTIVE');
  assert.equal(active.length,1);
  assert.deepEqual(result.ids,[active[0].id]);
  assert.equal(active[0].target_item_id,target.id);
  // With maintenance enabled the scheduler may already have reserved the entire ring.
  if (!full) assert.equal(after.item.reserved,false);
  return snapshot;
}
async function chainDetail(page,chain) {
  await go(page,'exchanges/'+chain,'Условия обмена');
  await page.getByRole('heading',{name:'Что участники отдают и получают'}).waitFor();
  // Read the committed state using the same authenticated browser session.
  // Participant and staff decisions and delivery operations use the browser controls.
  const response=await page.request.get(base+'/api/exchanges/'+chain);
  assert.equal(response.status(),200);
  return response.json();
}

async function chooseShipmentItems(page,planner,ids,transfers) {
  const remaining=new Set(ids.map(String));
  while (remaining.size) {
    const itemsList=planner.locator('.shipment-items');
    await itemsList.waitFor();
    const checkboxes=itemsList.getByRole('checkbox');
    const currentIds=await checkboxes.evaluateAll(inputs=>inputs.map(input=>input.value));
    for (const id of currentIds) {
      if (!remaining.has(id)) continue;
      const transfer=transfers.find(t=>String(t.id)===id);
      const option=itemsList.locator('input[value="'+id+'"]');
      await option.check();
      assert.equal(await option.getAttribute('aria-label'),transfer.title);
      remaining.delete(id);
    }
    if (remaining.size) {
      const next=planner.getByRole('button',{name:'Дальше',exact:true});
      assert.equal(await next.count(),1,'Transfer is missing from dispatch candidates');
      assert(await next.isEnabled());
      const response=page.waitForResponse(r=>{
        const url=new URL(r.url());
        return url.pathname==='/api/transfers'&&url.searchParams.get('dispatch')==='true';
      });
      await next.click();
      assert.equal((await response).status(),200);
    }
  }
  await planner.getByText('Выбрано '+ids.length+' из 50',{exact:true}).waitFor();
}

async function proposeFixture(lead,items) {
  // Maintenance is intentionally disabled on this isolated fixture. Initiate matching through
  // the existing owner API, then use the real proposal in the participant's cabinet.
  const csrfResponse=await lead.request.get(base+'/api/auth/csrf');
  assert.equal(csrfResponse.status(),200);
  const csrf=await csrfResponse.json();
  const headers={[csrf.headerName]:csrf.token};
  const candidatesResponse=await lead.request.get(base+'/api/exchanges/cycles/'+items[0].id+'?maxItems='+items.length);
  assert.equal(candidatesResponse.status(),200);
  const candidates=await candidatesResponse.json();
  assert(candidates.some(c=>JSON.stringify(c.itemIds)===JSON.stringify(items.map(i=>i.id))),JSON.stringify(candidates));
  const proposal=await lead.request.post(base+'/api/exchanges/proposals/'+items[0].id,{headers,data:{maxItems:items.length}});
  assert.equal(proposal.status(),200);
  const {chainId:chain}=await proposal.json();
  return chain;
}

try {
  const items=full ? await full.prepare({newPage,signIn,login,pages,go,postUI,openItem}) : fixture;
  let snapshot;
  for (let i=0;i<items.length;i++) {
    if ((full||mode==='choice') && i===items.length-1) snapshot=await chooseFromPreview(items[i],items[0],items);
    else await saveWish(items[i],items[(i+1)%items.length],Boolean(full)||mode==='choice'||mode==='exact'||(mode==='mixed'&&i===0));
  }
  console.log('Browser: '+items.length+' wishes saved ('+mode+')');
  const lead=await login(items[0].owner_id);
  const chain=full ? await full.waitForAutomaticChain(items) : await proposeFixture(lead,items);
  assert(chain);
  console.log('Browser: proposal '+chain);
  await go(lead,'exchanges/pending','Ждут моего ответа');
  const nav=lead.getByRole('navigation',{name:'Разделы'}).getByRole('link',{name:/Обмены/});
  await nav.locator('.nav-counter').waitFor();
  assert.equal(await nav.getAttribute('href'),'#exchanges/pending');
  await lead.locator('.exchange-list-row').filter({hasText:items[0].title}).filter({hasText:items[1].title}).first().getByRole('button',{name:'Открыть обмен'}).click();
  assert.equal(new URL(lead.url()).hash,'#exchanges/'+chain);
  await lead.getByRole('heading',{name:'Условия обмена'}).waitFor();
  for (const [i,row] of items.entries()) {
    const page=await login(row.owner_id);
    const before=await chainDetail(page,chain);
    assert.equal(before.links.length,items.length);
    const pair=page.locator('.exchange-pair');
    const own=before.links.find(link=>link.offered_item_id===row.id);
    assert(own);
    if (full) {
      assert.equal(own.offered_owner_id,row.owner_id);
      assert.equal(own.desired_item_id,items[(i+1)%items.length].id);
    }
    await pair.getByRole('heading',{name:'Вы отдаёте'}).waitFor();
    await pair.getByRole('heading',{name:'Вы получаете'}).waitFor();
    await pair.locator('.exchange-side').nth(0).getByRole('link',{name:new RegExp(escapeRegex(own.offered_title))}).waitFor();
    await pair.locator('.exchange-side').nth(1).getByRole('link',{name:new RegExp(escapeRegex(own.desired_title))}).waitFor();
    await page.getByText('Согласились '+i+' из '+items.length,{exact:true}).waitFor();
    if (i===0) {
      await page.setViewportSize({width:390,height:844});
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth+2));
      const links=pair.getByRole('link');
      assert.equal(await links.count(),2);
      await links.nth(1).click();
      const dialog=page.getByRole('dialog',{name:'Карточка вещи'});
      await dialog.getByRole('heading',{name:own.desired_title,exact:true}).waitFor();
      await dialog.locator('img').first().evaluate(img=>img.decode());
      await dialog.getByRole('button',{name:'Закрыть карточку'}).click();
      await page.getByRole('heading',{name:'Условия обмена'}).waitFor();
      await page.setViewportSize({width:1440,height:1000});
    }
    const profileResponse=await page.request.get(base+'/api/profile');
    const pickupPointsResponse=await page.request.get(base+'/api/pickup-points');
    assert.equal(profileResponse.status(),200);
    assert.equal(pickupPointsResponse.status(),200);
    const {profile}=await profileResponse.json();
    const point=(await pickupPointsResponse.json()).find(p=>p.id===profile.default_pickup_point_id);
    assert(point);
    const pointLabel=[point.name,point.city,point.address].filter(Boolean).join(' · ');
    await page.locator('.confirmation-point').getByText(pointLabel,{exact:true}).waitFor();
    if (i===0) {
      await page.getByRole('link',{name:'Изменить пункт выдачи'}).click();
      await page.getByRole('button',{name:'Вернуться к обмену'}).click();
      await page.locator('.confirmation-point').getByText(pointLabel,{exact:true}).waitFor();
      assert.equal(new URL(page.url()).hash,'#exchanges/'+chain);
    }
    const decline=decision==='decline'&&i===0;
    const result=await postUI(page,'/api/exchanges/'+chain+'/decision',page.getByRole('button',{name:decline?'Отказаться':'Принять обмен',exact:true}));
    assert.equal(result.status,decline?'CANCELLED':i===items.length-1?'CONFIRMED':'AWAITING_CONFIRMATION');
    await page.getByRole('status').filter({hasText:decline?'Обмен отменён':'Согласие записано'}).waitFor();
    await page.getByRole('button',{name:'Принять обмен',exact:true}).waitFor({state:'hidden'});
    const pending=await page.request.get(base+'/api/exchanges?section=pending');
    assert.equal(pending.status(),200);
    assert(!(await pending.json()).some(r=>r.id===chain));
    if (decline) break;
  }
  if (decision==='decline') {
    const cancelled=await chainDetail(lead,chain);
    assert.equal(cancelled.chain.status,'CANCELLED');
    assert.equal(cancelled.reservations.length,0);
    assert.equal(await lead.getByRole('button',{name:'Принять обмен',exact:true}).count(),0);
    assert.equal(await lead.getByText('Ждём ответ',{exact:true}).count(),0);
    assert.equal(await lead.getByRole('button',{name:'Подать претензию',exact:true}).count(),0);
    await lead.getByRole('navigation',{name:'Разделы обменов'}).getByRole('link',{name:'История'}).click();
    await lead.locator('.exchange-list-row').filter({hasText:items[0].title}).filter({hasText:'Отменено'}).first().waitFor();
    assert.deepEqual(errors,[]);
    console.log('PASS browser: declining a live proposal clears reminders and reservations and shows history. Chain '+chain);
  } else {
    const operator=await login(8);
    const agreed=await chainDetail(operator,chain);
    assert.equal(agreed.transfers.length,items.length);
    if (full) full.checkRoutes(items,agreed.transfers);
    console.log('Browser: '+items.length+' consents');
    await go(lead,'transfers/mine','Мои передачи');
    const ownedTransfer=agreed.transfers.find(t=>t.sender_id===items[0].owner_id);
    const mine=lead.locator('.transfer-list-row').filter({hasText:items[0].title});
    await mine.getByText('Вы отдаёте',{exact:true}).waitFor();
    await mine.getByText('Принесите вещь в пункт сдачи',{exact:true}).waitFor();
    assert.equal(await lead.getByRole('button',{name:'Применить фильтр'}).count(),0);
    await go(operator,'transfers/queue','Очередь передач');
    await operator.getByRole('button',{name:'Применить фильтр'}).waitFor();
    await go(lead,'profile','Личные данные');
    const pointsResponse=await lead.request.get(base+'/api/pickup-points');
    assert.equal(pointsResponse.status(),200);
    const points=await pointsResponse.json();
    const original=points.find(p=>p.id===ownedTransfer.source_pickup_point_id);
    assert(original);
    await lead.getByLabel('Поиск пункта по городу или адресу').fill(original.city);
    const pointSelect=lead.getByLabel('Пункт выдачи по умолчанию');
    await pointSelect.waitFor();
    await pointSelect.locator('option[value="'+original.id+'"]').waitFor({state:'attached'});
    assert.match(await pointSelect.locator('option:checked').textContent(),new RegExp(escapeRegex(original.address)));
    const alternate=points.find(p=>p.id!==original.id);
    if (alternate) {
      await lead.getByLabel('Поиск пункта по городу или адресу').fill(alternate.address);
      await pointSelect.selectOption(String(alternate.id));
      const save=lead.waitForResponse(r=>r.request().method()==='PATCH'&&new URL(r.url()).pathname==='/api/profile');
      await lead.getByRole('button',{name:'Сохранить профиль'}).click();
      assert.equal((await save).status(),204);
      await lead.getByRole('status').filter({hasText:'Профиль обновлён'}).waitFor();
      const transferResponse=await lead.request.get(base+'/api/transfers/'+ownedTransfer.id);
      assert.equal(transferResponse.status(),200);
      assert.equal((await transferResponse.json()).transfer.source_pickup_point_id,original.id);
      await lead.getByLabel('Поиск пункта по городу или адресу').fill(original.address);
      await pointSelect.selectOption(String(original.id));
      const restore=lead.waitForResponse(r=>r.request().method()==='PATCH'&&new URL(r.url()).pathname==='/api/profile');
      await lead.getByRole('button',{name:'Сохранить профиль'}).click();
      assert.equal((await restore).status(),204);
    }
    const routes=new Map();
    for (const transfer of agreed.transfers) {
      const id=transfer.id;
      await go(operator,'transfers/'+id,'Передача вещи');
      await operator.locator('summary').filter({hasText:'Оформить приёмку'}).click();
      await operator.getByLabel('Фактическое состояние').selectOption(items.find(i=>i.id===transfer.item_id).condition);
      await operator.getByLabel('Решение по приёмке').selectOption('true');
      await postUI(operator,'/api/transfers/'+id+'/intake',operator.getByRole('button',{name:'Принять вещь',exact:true}),204);
      const key=[transfer.source_pickup_point_id,transfer.destination_pickup_point_id].join(',');
      const group=routes.get(key)||[];
      group.push(id); routes.set(key,group);
    }
    console.log('Browser: all intake acts recorded');
    let verifiedRouteReset=false;
    for (const [key,ids] of routes) {
      const [a,b]=key.split(',');
      if (a===b) continue;
      await go(operator,'shipments','Рейсы');
      await operator.locator('summary').filter({hasText:'Сформировать рейс'}).click();
      const planner=operator.locator('.shipment-planner');
      await planner.getByLabel('Пункт отправления').selectOption(a);
      const destination=planner.getByLabel('Пункт назначения');
      await destination.selectOption(b);
      await chooseShipmentItems(operator,planner,ids,agreed.transfers);
      if (!verifiedRouteReset) {
        await destination.selectOption('');
        await planner.getByText('Выбрано 0 из 50',{exact:true}).waitFor();
        assert(await planner.getByRole('button',{name:'Создать рейс'}).isDisabled());
        await destination.selectOption(b);
        await chooseShipmentItems(operator,planner,ids,agreed.transfers);
        verifiedRouteReset=true;
      }
      const shipmentRequest=operator.waitForRequest(r=>r.method()==='POST'&&new URL(r.url()).pathname==='/api/shipments');
      const shipment=(await postUI(operator,'/api/shipments',planner.getByRole('button',{name:'Создать рейс'}),201)).id;
      const body=(await shipmentRequest).postDataJSON();
      assert.equal(body.origin,Number(a));assert.equal(body.destination,Number(b));
      assert.deepEqual([...body.transferIds].sort((a,b)=>a-b),[...ids].sort((a,b)=>a-b));
      for (const status of ['IN_TRANSIT','ARRIVED']) {
        await operator.getByRole('heading',{name:'Рейс №'+shipment}).waitFor();
        await operator.getByLabel('Действие с рейсом').selectOption(status);
        await postUI(operator,'/api/shipments/'+shipment+'/status',operator.getByRole('button',{name:status==='IN_TRANSIT'?'Отправить рейс':'Подтвердить прибытие'}),204);
        await operator.getByRole('status').filter({hasText:'Рейс обновлён'}).waitFor();
      }
    }
    console.log('Browser: shipments arrived');
    for (const transfer of agreed.transfers) {
      const id=transfer.id;
      const recipient=await login(transfer.recipient_id);
      await go(recipient,'transfers/'+id,'Передача вещи');
      const {code}=await postUI(recipient,'/api/transfers/'+id+'/code',recipient.getByRole('button',{name:'Получить код выдачи'}));
      assert.match(code,/^\d{8}$/);
      await recipient.locator('.code strong').filter({hasText:code}).waitFor();
      await go(operator,'transfers/'+id,'Передача вещи');
      await operator.locator('summary').filter({hasText:'Выдать или оформить отказ'}).click();
      await operator.getByLabel('Восьмизначный код').fill(code);
      await operator.getByLabel('Решение получателя').selectOption('true');
      const result=await postUI(operator,'/api/transfers/'+id+'/handover',operator.getByRole('button',{name:'Выдать вещь',exact:true}));
      assert(result.accepted);
    }
    const admin=await login(10);
    await chainDetail(admin,chain);
    assert.equal(await admin.locator('summary').filter({hasText:'Отменить обмен'}).count(),0);
    await postUI(admin,'/api/exchanges/'+chain+'/complete',admin.getByRole('button',{name:'Закрыть обмен'}),204);
    await admin.getByRole('status').filter({hasText:'Цепочка закрыта'}).waitFor();
    const final=await chainDetail(admin,chain);
    assert.equal(final.chain.status,'COMPLETED');
    assert.equal(final.reservations.length,0);
    assert(final.transfers.every(t=>t.delivery_status==='RECEIVED'));
    await chainDetail(lead,chain);
    await lead.getByRole('navigation',{name:'Разделы обменов'}).getByRole('link',{name:'История'}).click();
    const historical=lead.locator('.exchange-list-row').filter({hasText:items[0].title}).filter({hasText:'Завершено'}).first();
    await historical.getByRole('button',{name:'Открыть обмен'}).click();
    await lead.locator('.exchange-pair').getByRole('link').nth(1).click();
    const historyDialog=lead.getByRole('dialog',{name:'Карточка вещи'});
    await historyDialog.locator('img').first().evaluate(img=>img.decode());
    assert.deepEqual(errors,[]);
    if (full) await full.assertCompleted(items,chain,snapshot);
    console.log('PASS browser: normal login, real photos, '+mode+' wishes, '+items.length+'-way cycle, all consents, intake, shipments, pickup codes, complete. Chain '+chain);
  }
} catch(error) {
  if (full) {
    // Playwright diagnostics, page HTML and screenshots can contain one-time codes.
    if (error instanceof full.FlowError || error instanceof full.DatabaseCheckError) throw error;
    const location=error.stack?.match(/(?:test-avito-browser|krug-e2e(?:-db)?)\.mjs:\d+:\d+/)?.[0];
    throw new Error('Full E2E failed at '+(location??'browser startup')+' ('+error.name+')');
  }
  await fs.mkdir('/tmp/krug-browser-failure',{recursive:true});
  for (const [id,page] of pages) {
    await page.screenshot({path:'/tmp/krug-browser-failure/'+id+'.png',fullPage:false}).catch(()=>{});
    await fs.writeFile('/tmp/krug-browser-failure/'+id+'.html',await page.content()).catch(()=>{});
  }
  throw error;
} finally {
  await browser.close();
}
