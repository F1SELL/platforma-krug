/** The full browser flow uses a dedicated local application, Mailpit and database. */
import assert from 'node:assert/strict';
import {randomBytes,randomInt,randomUUID} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {setTimeout as delay} from 'node:timers/promises';
import {assertStaffLogins,beforeChoice,preflight,pendingChain} from './krug-e2e-db.mjs';
export {assertCompleted,DatabaseCheckError} from './krug-e2e-db.mjs';

// Only use static diagnostics here. Browser errors may include form values and verification URLs.
export class FlowError extends Error {}

const base='http://127.0.0.1:18083';
const mail='http://127.0.0.1:18025';

export function checkConfig(env) {
  if (env.KRUG_TEST_URL!==base || env.KRUG_TEST_DATABASE!=='krug_avito_e2e' ||
      (env.KRUG_TEST_MAIL && env.KRUG_TEST_MAIL!==mail))
    throw new Error('Use only the dedicated local E2E application, krug_avito_e2e and local Mailpit');
  if (!env.KRUG_DEMO_PASSWORD) throw new Error('Set KRUG_DEMO_PASSWORD for the local staff accounts');
  if (env.KRUG_UI_DECISION && env.KRUG_UI_DECISION!=='accept')
    throw new Error('Full mode requires all four participants to accept');
}

// Use the project's demonstration JPEGs. The browser hides 1x1 placeholder images.
export async function examples() {
  const file=new URL('../step 2/Даталогическая модель — цепочки без версий/13_демо_фотографии.sql',import.meta.url);
  const sql=await readFile(file,'utf8');
  const rows=[...sql.matchAll(/\('([^']+)',\s*'(\/9j\/[A-Za-z0-9+/=]+)'\)/g)].slice(0,4);
  assert.equal(rows.length,4,'Expected four sample photos in script 13');
  return rows.map(([,title,data])=>({title,buffer:Buffer.from(data,'base64')}));
}

async function mailpit(path) {
  const response=await fetch(mail+'/api/v1/'+path,{redirect:'error',signal:AbortSignal.timeout(5000)});
  if (!response.ok) throw new FlowError('Mailpit is unavailable');
  return response.json();
}

export function verificationLink(text) {
  const link=text.split(/\s+/).find(word=>word.startsWith(base+'/verify?token='));
  if (!link || !/^\/verify\?token=[a-f0-9]{64}$/.test(link.slice(base.length)))
    throw new FlowError('Unexpected verification link. Check KRUG_PUBLIC_BASE_URL');
  return link;
}

async function readConfirmation(email) {
  const deadline=Date.now()+30000;
  do {
    const {messages}=await mailpit('messages');
    const message=messages.find(m=>m.To.some(to=>to.Address===email));
    if (message) {
      const body=await mailpit('message/'+encodeURIComponent(message.ID));
      return verificationLink(body.Text);
    }
    await delay(500);
  } while (Date.now()<deadline);
  throw new FlowError('Mailpit did not receive confirmation for the new participant');
}

async function register(page,index,signIn) {
  const email='krug-'+randomUUID()+'@example.test';
  const password=randomBytes(24).toString('hex');
  await page.goto(base+'/register');
  const form=page.locator('form[action="/register"]');
  await form.getByLabel('Имя и фамилия').fill('Участник Круга '+index);
  await form.getByLabel('Электронная почта').fill(email);
  await form.locator('[name="password"]').fill(password);
  await form.getByLabel('Повторите пароль').fill(password);
  await form.getByRole('button',{name:'Зарегистрироваться'}).click();
  await page.getByRole('status').filter({hasText:'Запрос на регистрацию принят'}).waitFor();
  await page.goto(await readConfirmation(email));
  await page.getByRole('button',{name:'Подтвердить электронную почту'}).click();
  await page.getByRole('status').filter({hasText:'Электронная почта подтверждена'}).waitFor();
  await signIn(page,email,password);
  const response=await page.request.get(base+'/api/auth/me');
  assert.equal(response.status(),200);
  const actor=await response.json();
  assert.deepEqual(actor.roles,['PARTICIPANT']);
  assert(Number.isSafeInteger(actor.id) && actor.id>0);
  return actor.id;
}

async function setPickupPoint(page,pointId) {
  await page.getByLabel('Пункт выдачи по умолчанию').selectOption(String(pointId));
  const [response]=await Promise.all([
    page.waitForResponse(r=>r.request().method()==='PATCH' && r.url()===base+'/api/profile'),
    page.getByRole('button',{name:'Сохранить профиль'}).click()
  ]);
  assert.equal(response.status(),204);
  await page.getByRole('status').filter({hasText:'Профиль обновлён'}).waitFor();
  const me=await page.request.get(base+'/api/auth/me');
  assert.equal((await me.json()).pickupPointId,pointId);
}

async function publish(page,item,buffer,value,open,postUI) {
  await page.getByRole('button',{name:/^Добавить вещь/}).first().click();
  const form=page.locator('#create-publication');
  await form.getByLabel('Название').fill(item.title);
  await form.getByLabel('Категория').selectOption(String(item.category_id));
  await form.getByLabel('Описание').fill('Вещь для кругового обмена в хорошем состоянии.');
  await form.getByLabel('Состояние').selectOption(item.condition);
  await form.getByLabel('Оценка в баллах').fill(String(value));
  await form.getByLabel('Фотографии (хотя бы одна)').setInputFiles({name:'item.jpg',mimeType:'image/jpeg',buffer});
  await form.getByRole('checkbox',{name:/Рассматривать другие предложения/}).setChecked(open);
  const {id}=await postUI(page,'/api/items/publish',form.getByRole('button',{name:'Отправить на модерацию'}),201);
  assert(Number.isSafeInteger(id) && id>0);
  const dialog=page.getByRole('dialog',{name:'Карточка вещи'});
  await dialog.getByText(/Карточка отправлена на модерацию/).waitFor();
  await dialog.locator('img').first().evaluate(img=>img.decode());
  return id;
}

export async function prepare({newPage,signIn,login,pages,go,postUI,openItem}) {
  const {categoryId,pointIds,auditId}=await preflight();
  const samples=await examples();
  await mailpit('messages');
  const admin=await login(10);
  await login(8);
  await assertStaffLogins(auditId);

  // Equal values outside the seed range isolate the open participant from unrelated proposals.
  const value=randomInt(10000000,90000000);
  const run=randomUUID().slice(0,8);
  const items=[];
  for (const [i,sample] of samples.entries()) {
    console.log('Browser: registration and pickup point '+(i+1)+'/4');
    const page=await newPage();
    const owner=await register(page,i+1,signIn);
    assert(!pages.has(owner),'Each participant must have a separate account');
    pages.set(owner,page);
    const point=pointIds[i%2];
    await go(page,'profile','Личные данные');
    await setPickupPoint(page,point);
    console.log('Browser: publication and moderation '+(i+1)+'/4');
    const item={owner_id:owner,category_id:categoryId,condition:'GOOD',title:sample.title+' '+run,point};
    await go(page,'mine','Мои вещи');
    item.id=await publish(page,item,sample.buffer,value,i===samples.length-1,postUI);
    const dialog=await openItem(admin,item,'moderation');
    await dialog.locator('summary').filter({hasText:'Решение модерации'}).click();
    await dialog.getByLabel('Одобрить карточку').selectOption('true');
    assert.equal(Number(await dialog.getByLabel('Итоговая оценка').inputValue()),value);
    await postUI(admin,'/api/items/'+item.id+'/moderation',dialog.getByRole('button',{name:'Сохранить решение'}),204);
    await dialog.waitFor({state:'hidden'});
    items.push(item);
  }
  return items;
}

export async function observeOpenChoice(items) {
  // The SQL checks prove eligibility independently of when the scheduler happens to run.
  await beforeChoice(items);
  await delay(4000);
  return beforeChoice(items);
}

export async function waitForAutomaticChain(items) {
  const deadline=Date.now()+150000;
  do {
    const id=await pendingChain(items);
    if (id!==null) return id;
    await delay(1000);
  } while (Date.now()<deadline);
  throw new FlowError('No automatic proposal within 150 seconds. Check ExchangeMaintenance');
}

export function checkRoutes(items,transfers) {
  assert.equal(transfers.length,items.length);
  for (const [i,item] of items.entries()) {
    // Each owner wants the next item, so this item goes to the previous owner.
    const receiver=items[(i+items.length-1)%items.length];
    const transfer=transfers.find(t=>t.item_id===item.id);
    assert(transfer);
    assert.equal(transfer.sender_id,item.owner_id);
    assert.equal(transfer.recipient_id,receiver.owner_id);
    assert.equal(transfer.source_pickup_point_id,item.point);
    assert.equal(transfer.destination_pickup_point_id,receiver.point);
    assert.notEqual(item.point,receiver.point);
  }
}
