#!/usr/bin/env python3
"""Prepare two manually finishable real-item rings in the dedicated local demo."""
import collections
import importlib.util
import json
import os
from pathlib import Path
import subprocess

HERE=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('accepted_api',HERE/'test-accepted-api.py')
api=importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
DB='krug_avito_demo'
if api.BASE!='http://127.0.0.1:18080' or os.environ.get('PGHOST')!='127.0.0.1' or os.environ.get('PGPORT')!='55433':
    raise SystemExit('Only the local Avito demo on port 18080/55433 can be prepared.')


def sql(query):
    return subprocess.check_output(['psql','-X','-qAt','-v','ON_ERROR_STOP=1','-d',DB,'-c',query],text=True).strip()


def rows(query):
    return json.loads(sql("SELECT coalesce(json_agg(t),'[]') FROM ("+query+") t"))


def groups():
    catalog=rows("""SELECT i.id,i.owner_id,i.category_id,c.name AS category,i.title,i.exchange_value,
        p.email,p.password_hash='seed-no-login' AS unused_login
        FROM items i JOIN participants p ON p.id=i.owner_id JOIN categories c ON c.id=i.category_id
        WHERE i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
        AND p.status='ACTIVE' AND p.email_verified AND c.is_active
        AND NOT EXISTS(SELECT 1 FROM item_reservations ir WHERE ir.item_id=i.id)
        AND EXISTS(SELECT 1 FROM photos p WHERE p.item_id=i.id AND p.file_name LIKE 'avito-%')
        ORDER BY i.id""")
    by_category=collections.defaultdict(list)
    for row in catalog: by_category[row['category_id']].append(row)
    buckets=collections.defaultdict(list)
    for row in catalog:
        if not row['unused_login'] or not 1001<=row['id']<=4000 or row['email']!=f"demo-{row['owner_id']}@example.test":
            continue
        if sum(abs(r['exchange_value']-row['exchange_value'])<=20 for r in by_category[row['category_id']])!=1:
            continue
        buckets[row['exchange_value']//20].append(row)
    used=set()
    selected=[]
    # Five-node category-only case first because it has stricter eligibility.
    for size in (5,4):
        for _,bucket in sorted(buckets.items(),key=lambda x:-len(x[1])):
            group=[]
            for row in bucket:
                if row['owner_id'] in used or row['owner_id'] in {r['owner_id'] for r in group} or row['category_id'] in {r['category_id'] for r in group}:
                    continue
                group.append(row)
                if len(group)==size: break
            if len(group)==size:
                selected.append(group)
                used.update(r['owner_id'] for r in group)
                break
        else: raise AssertionError(f'No untouched demo group of {size} items')
    return selected


def prepare(group,category_only):
    for index,row in enumerate(group):
        owner=row['owner_id']
        sql(f"""UPDATE participants SET password_hash=(SELECT password_hash FROM participants WHERE id=4)
               WHERE id={owner} AND password_hash='seed-no-login' AND email='demo-{owner}@example.test'""")
        browser=api.Browser(owner)
        profile=browser.request('GET','/api/profile')['profile']
        browser.request('PATCH','/api/profile',{'fullName':profile['full_name'],'phone':profile.get('phone'),'pickupPointId':1+index%2},204)
        details=browser.request('GET',f"/api/items/{row['id']}")
        for wish in details['wishes']:
            if wish['status']=='ACTIVE':
                browser.request('DELETE',f"/api/items/{row['id']}/wishes/{wish['id']}",expected=204)
        assert any(p['file_name'].startswith('avito-') for p in details['photos'])
    # Leave only the first participant's wish for the live demonstration.
    for index,row in enumerate(group[1:],1):
        target=group[(index+1)%len(group)]
        body={'categoryId':target['category_id']}
        if not category_only: body['targetItemId']=target['id']
        api.Browser(row['owner_id']).post(f"/api/items/{row['id']}/wishes",body,201)
    lead=api.Browser(group[0]['owner_id'])
    assert lead.request('GET',f"/api/exchanges/cycles/{group[0]['id']}?tolerance=20&maxItems={len(group)}")==[]


def doc(groups):
    def escape(value): return str(value).replace('|','\\|').replace('\n',' ')
    lines=['# Демонстрация обмена на реальных вещах Avito','',
           'Сайт [http://localhost:18080/](http://localhost:18080/), пароль всех указанных локальных демо-аккаунтов `Krug-demo-2026!`. Для входа в несколько аккаунтов используйте отдельные профили браузера или выход и повторный вход.','',
           'Подготовлены две независимые группы. В каждой группе остальные участники уже внесли желания. Первому участнику предстоит самостоятельно добавить последнее желание, проверить цикл и предложить обмен. Все вещи имеют оригинальные фотографии и цену из датасета. Планировщик на этой демонстрационной базе выключен для воспроизводимой демонстрации вручную.','']
    for group,category_only in [(groups[1],False),(groups[0],True)]:
        lines.extend([f'## Сценарий из {len(group)} вещей — '+('желание по категории' if category_only else 'конкретная вещь'),'',
                      '| Вход | Отдаёт (ID) | Оценка | Хочет получить |','| --- | --- | ---: | --- |'])
        for index,row in enumerate(group):
            target=group[(index+1)%len(group)]
            desired=target['category'] if category_only else f"{target['title']} (№{target['id']})"
            lines.append(f"| `{row['email']}` | {escape(row['title'])} (№{row['id']}) | {row['exchange_value']:g} | {escape(desired)} |")
        first,target=group[:2]
        lines.extend(['',f"1. Войдите под `{first['email']}`.",
                      f"2. Откройте «Мои вещи» и найдите «{first['title']}» (№{first['id']}).",
                      (f"3. В разделе «Желания для этой вещи» выберите категорию «{target['category']}», оставив номер конкретной вещи пустым." if category_only else
                       f"3. В каталоге найдите «{target['title']}» (№{target['id']}). В карточке нажмите «Хочу именно эту вещь», выберите свою вещь «{first['title']}» и сохраните желание."),
                      f"4. В своей карточке откройте «Подбор кругового обмена», укажите допуск 20 и максимум {len(group)} вещей. Нажмите «Проверить возможные циклы», затем «Предложить обмен».",
                      '5. По очереди войдите под всеми участниками из таблицы, откройте раздел «Цепочки» и согласитесь. В системе появятся передачи.',
                      '6. Войдите под `demo-8@example.test` (оператор), отметьте приёмку каждой вещи с фактическим состоянием. Сформируйте рейсы между пунктами и дождитесь статуса «Прибыл».',
                      '7. Каждый получатель в разделе «Передачи» получает восьмизначный код. Оператор подтверждает выдачу по этому коду.',
                      '8. Войдите под `demo-10@example.test` (администратор), откройте цепочку и нажмите «Закрыть обмен». Вещи перейдут в архив, резервы будут сняты.',''])
    output=HERE.parent/'reports'/'Демонстрация обмена Avito.md'
    output.write_text('\n'.join(lines),encoding='utf-8')
    print(output)


if __name__=='__main__':
    api.wait_ready()
    chosen=groups()
    prepare(chosen[0],True)
    prepare(chosen[1],False)
    doc(chosen)
