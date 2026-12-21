/** Browser E2E: independently log in as each owner, operator and admin. */
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import {createRequire} from 'node:module';
const require = createRequire(import.meta.url);
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const base = process.env.KRUG_TEST_URL || 'http://127.0.0.1:18081';
if (base !== 'http://127.0.0.1:18081') throw new Error('Use isolated Avito test application');
const items = JSON.parse(await fs.readFile(process.argv[2], 'utf8'));
assert(items.length>=4 && items.length<=8);
const mode=process.env.KRUG_UI_MODE||'mixed';
assert(['mixed','exact','category'].includes(mode));
const password = process.env.KRUG_DEMO_PASSWORD || 'Krug-demo-2026!';
const browser = await chromium.launch({headless:true,
  ...(process.env.CHROME_EXECUTABLE ? {executablePath:process.env.CHROME_EXECUTABLE} : {})});
const pages = new Map();
const errors = [];
let navigation=0;

async function login(id) {
  if (pages.has(id)) return pages.get(id);
  const context = await browser.newContext({viewport:{width:1440,height:1000}});
  const page = await context.newPage();
  page.on('pageerror', error => errors.push(error.message));
  page.setDefaultTimeout(20000);
  await page.goto(base+'/login');
  await page.getByLabel('Электронная почта').fill('demo-'+id+'@example.test');
  await page.getByLabel('Пароль').fill(password);
  await page.getByRole('button',{name:'Войти',exact:true}).click();
  await page.getByRole('navigation',{name:'Разделы'}).waitFor();
  pages.set(id,page);
  return page;
}

async function go(page, hash, heading) {
  await page.goto(base+'/?browserTest='+ (++navigation) +'#'+hash);
  await page.getByRole('heading',{name:heading,exact:true}).first().waitFor();
}
async function postUI(page, path, button, status=200) {
  const responsePromise = page.waitForResponse(r => r.request().method()==='POST' &&
    new URL(r.url()).pathname===path);
  await button.click();
  const response = await responsePromise;
  if (response.status()!==status) throw new Error(path+' returned '+response.status()+': '+await response.text());
  return status===204 ? null : await response.json();
}
async function openItem(page, item, mine) {
  await go(page,mine?'mine':'catalog',mine?'Мои вещи':'Каталог');
  await page.getByLabel('Поиск по названию').fill(item.title);
  await page.getByRole('button',{name:'Найти вещи'}).click();
  const card = page.locator('article').filter({has:page.getByRole('heading',{name:item.title,exact:true})});
  await card.first().waitFor();
  const dialog=page.getByRole('dialog',{name:'Карточка вещи'});
  for (let index=0;index<await card.count();index++) {
    await card.nth(index).getByRole('button').click();
    const meta=dialog.getByText(/^Вещь №\d+ ·/);
    await meta.waitFor();
    if ((await meta.textContent()).startsWith('Вещь №'+item.id+' ·')) {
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
  const dialog=await openItem(page,exact?target:source,!exact);
  if (exact) {
    await dialog.locator('summary').filter({hasText:'Хочу именно эту вещь'}).click();
    await dialog.getByLabel('Что готовы отдать').selectOption(String(source.id));
  } else {
    await dialog.locator('summary').filter({hasText:'Желания для этой вещи'}).click();
    await dialog.getByLabel('Желаемая категория').selectOption(String(target.category_id));
    assert.equal(await dialog.getByLabel('Номер конкретной вещи').inputValue(),'');
  }
  await postUI(page,'/api/items/'+source.id+'/wishes',dialog.getByRole('button',{name:'Сохранить желание'}),201);
  await page.getByRole('status').filter({hasText:'Желание добавлено'}).waitFor();
}
async function chainDetail(page,chain) {
  await go(page,'exchanges/'+chain,'Цепочка №'+chain);
  await page.getByRole('heading',{name:'Что участники отдают и получают'}).waitFor();
  // Read the committed state using the same authenticated browser session.
  // All business operations in this test are performed through UI controls.
  const response=await page.request.get(base+'/api/exchanges/'+chain);
  assert.equal(response.status(),200);
  return response.json();
}

try {
  for (let i=0;i<items.length;i++) await saveWish(items[i],items[(i+1)%items.length],mode==='exact'||(mode==='mixed'&&i===0));
  console.log('Browser: '+items.length+' wishes saved ('+mode+')');
  const lead=await login(items[0].owner_id);
  const dialog=await openItem(lead,items[0],true);
  await dialog.locator('summary').filter({hasText:'Подбор кругового обмена'}).click();
  const scanForm=dialog.getByRole('button',{name:'Проверить возможные циклы'}).locator('xpath=ancestor::form');
  await scanForm.getByLabel('Максимум вещей').fill(String(items.length));
  const cycleResponse=lead.waitForResponse(r=>new URL(r.url()).pathname==='/api/exchanges/cycles/'+items[0].id);
  await scanForm.getByRole('button',{name:'Проверить возможные циклы'}).click();
  const candidates=await (await cycleResponse).json();
  assert(candidates.some(c=>JSON.stringify(c.itemIds)===JSON.stringify(items.map(i=>i.id))),JSON.stringify(candidates));
  await dialog.locator('.cycle-list li').first().waitFor();
  const proposeForm=dialog.getByRole('button',{name:'Предложить обмен'}).locator('xpath=ancestor::form');
  await proposeForm.getByLabel('Максимум вещей').fill(String(items.length));
  const chain=(await postUI(lead,'/api/exchanges/proposals/'+items[0].id,proposeForm.getByRole('button',{name:'Предложить обмен'}))).chainId;
  assert(chain);
  console.log('Browser: proposal '+chain);
  await lead.getByRole('heading',{name:'Цепочка №'+chain}).waitFor();
  for (const [i,row] of items.entries()) {
    const page=await login(row.owner_id);
    const before=await chainDetail(page,chain);
    assert.equal(before.links.length,items.length);
    const result=await postUI(page,'/api/exchanges/'+chain+'/decision',page.getByRole('button',{name:'Согласиться',exact:true}));
    assert.equal(result.status,i===items.length-1?'CONFIRMED':'AWAITING_CONFIRMATION');
  }
  const operator=await login(8);
  const agreed=await chainDetail(operator,chain);
  assert.equal(agreed.transfers.length,items.length);
  console.log('Browser: '+items.length+' consents');
  const routes=new Map();
  for (const transfer of agreed.transfers) {
    const id=transfer.id;
    await go(operator,'transfers/'+id,'Передача №'+id);
    await operator.locator('summary').filter({hasText:'Оформить приёмку'}).click();
    await operator.getByLabel('Фактическое состояние').selectOption(items.find(i=>i.id===transfer.item_id).condition);
    await operator.getByLabel('Принять вещь').selectOption('true');
    await postUI(operator,'/api/transfers/'+id+'/intake',operator.getByRole('button',{name:'Записать акт'}),204);
    const key=[transfer.source_pickup_point_id,transfer.destination_pickup_point_id].join(',');
    const group=routes.get(key)||[];
    group.push(id); routes.set(key,group);
  }
  console.log('Browser: all intake acts recorded');
  for (const [key,ids] of routes) {
    const [a,b]=key.split(',');
    if (a===b) continue;
    await go(operator,'shipments','Рейсы');
    await operator.locator('summary').filter({hasText:'Сформировать рейс'}).click();
    await operator.getByLabel('Пункт отправления').selectOption(a);
    await operator.getByLabel('Пункт назначения').selectOption(b);
    await operator.getByLabel('Номера принятых передач через запятую').fill(ids.join(','));
    const shipment=(await postUI(operator,'/api/shipments',operator.getByRole('button',{name:'Создать рейс'}),201)).id;
    for (const status of ['IN_TRANSIT','ARRIVED']) {
      await operator.getByRole('heading',{name:'Рейс №'+shipment}).waitFor();
      await operator.getByLabel('Новое состояние').selectOption(status);
      await postUI(operator,'/api/shipments/'+shipment+'/status',operator.getByRole('button',{name:'Обновить рейс'}),204);
      await operator.getByRole('status').filter({hasText:'Рейс обновлён'}).waitFor();
    }
  }
  console.log('Browser: shipments arrived');
  for (const transfer of agreed.transfers) {
    const id=transfer.id;
    const recipient=await login(transfer.recipient_id);
    await go(recipient,'transfers/'+id,'Передача №'+id);
    const {code}=await postUI(recipient,'/api/transfers/'+id+'/code',recipient.getByRole('button',{name:'Получить код выдачи'}));
    assert.match(code,/^\d{8}$/);
    await recipient.locator('.code strong').filter({hasText:code}).waitFor();
    await go(operator,'transfers/'+id,'Передача №'+id);
    await operator.locator('summary').filter({hasText:'Выдать или оформить отказ'}).click();
    await operator.getByLabel('Восьмизначный код').fill(code);
    await operator.getByLabel('Получатель принимает вещь').selectOption('true');
    const result=await postUI(operator,'/api/transfers/'+id+'/handover',operator.getByRole('button',{name:'Подтвердить выдачу'}));
    assert(result.accepted);
  }
  const admin=await login(10);
  await chainDetail(admin,chain);
  await postUI(admin,'/api/exchanges/'+chain+'/complete',admin.getByRole('button',{name:'Закрыть обмен'}),204);
  await admin.getByRole('status').filter({hasText:'Цепочка закрыта'}).waitFor();
  const final=await chainDetail(admin,chain);
  assert.equal(final.chain.status,'COMPLETED');
  assert.equal(final.reservations.length,0);
  assert(final.transfers.every(t=>t.delivery_status==='RECEIVED'));
  assert.deepEqual(errors,[]);
  console.log('PASS browser: normal login, real photos, '+mode+' wishes, '+items.length+'-way cycle, all consents, intake, shipments, pickup codes, complete. Chain '+chain);
} catch(error) {
  await fs.mkdir('/tmp/krug-browser-failure',{recursive:true});
  for (const [id,page] of pages) {
    await page.screenshot({path:'/tmp/krug-browser-failure/'+id+'.png',fullPage:false}).catch(()=>{});
    await fs.writeFile('/tmp/krug-browser-failure/'+id+'.html',await page.content()).catch(()=>{});
  }
  throw error;
} finally {
  await browser.close();
}
