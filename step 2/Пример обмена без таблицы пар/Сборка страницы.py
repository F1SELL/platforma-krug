"""Build the demo after applying 01_schema.sql, 02_пример_обмена.sql and Дополнительные данные.sql.

Run with Python 3.10+, psql on PATH and PGHOST/PGPORT/PGDATABASE set to the demo database.
The HTML works offline and includes the existing large search tree.
"""

import json
import re
import subprocess
from html import escape
from pathlib import Path


DIRECTORY = Path(__file__).resolve().parent
GROUPS = {
    'catalog': ('Участники и каталог', {
        'participants': 'Участники', 'roles': 'Роли', 'participant_roles': 'Роли участников',
        'participant_email_verifications': 'Подтверждение почты', 'categories': 'Категории',
        'items': 'Вещи', 'wishes': 'Желания',
    }),
    'matching': ('Подбор и согласование', {
        'possible_links': 'Возможные звенья', 'exchange_chains': 'Предложения обмена',
        'chain_links': 'Состав цепочек', 'chain_participants': 'Ответы участников',
        'item_reservations': 'Действующие резервы',
    }),
    'delivery': ('Приёмка и доставка', {
        'pickup_points': 'Пункты приёма и выдачи', 'shipments': 'Рейсы',
        'transfers': 'Передачи вещей', 'link_intake_records': 'Акты приёмки',
    }),
    'control': ('Расчёты, споры и аудит', {
        'accounts': 'Счета баллов', 'ledger_entries': 'Проводки', 'disputes': 'Претензии и апелляции',
        'appeal_votes': 'Голоса по апелляциям', 'photos': 'Фотографии', 'audit_log': 'Журнал действий',
    }),
}
NOTES = {
    'wishes': 'Строки 201 и 202 — альтернативы владельца куртки. В 201 выбраны конкретные наушники. '
              'В 202 подходит любой допустимый экземпляр выбранной категории.',
    'possible_links': 'По wish_id находим желание и его item_id — предлагаемую вещь. '
                      'desired_item_id здесь указывает конкретную вещь, которую хотят получить.',
    'chain_links': 'Два столбца ключа определяют, какое звено входит в какое предложение. '
                   'Оценки сохраняются на момент публикации. Направление звена восстанавливается через желание.',
    'chain_participants': 'У цепочки 501 сохранился отказ Бориса, а Вера не успела ответить. У 502 оба согласия получены.',
    'item_reservations': 'У 501 резерв снят. В таблице остались два резерва 502. '
                         'Одна вещь может иметь только один действующий резерв.',
    'transfers': 'У 502 есть две реальные записи о том, кому сдавать и выдавать вещь. '
                 'Вычисленное звено направлено от предлагаемой вещи к желаемой, '
                 'а в передаче отправитель — текущий владелец желаемой вещи. '
                 'Обе выдачи ещё впереди. У 501 передач нет.',
    'shipments': 'Рейс 301 показывает отдельный случай межпунктовой перевозки. 502 обслуживается в одном пункте.',
    'link_intake_records': 'Записана приёмка настольной игры из 502. Изменение состояния выдачи — отдельное действие.',
    'ledger_entries': 'Две записи относятся к одному учебному пополнению из фонда, без связи с цепочкой.',
    'disputes': 'Претензия 701 касается отмены предложения 501, а строка 702 — её апелляция.',
    'photos': 'Миниатюрные PNG используются как демонстрационное содержимое BYTEA.',
    'audit_log': 'entity_type и entity_id обозначают объект события. Это логическая ссылка, обозначенная как объект аудита.',
}
TABLES = {name: label for _, tables in GROUPS.values() for name, label in tables.items()}
CORE_LINKS = (417, 432, 405, 489, 462)


def query(sql):
    command = ['psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-c', "SET TIME ZONE 'Europe/Moscow'; " + sql]
    return json.loads(subprocess.check_output(command, text=True, encoding='utf-8'))


def load_database():
    columns = query("""
        SELECT json_object_agg(table_name, columns) FROM (
            SELECT table_name, json_agg(column_name ORDER BY ordinal_position) AS columns
            FROM information_schema.columns
            WHERE table_schema = 'public' AND (table_schema, table_name) IN (
                SELECT table_schema, table_name FROM information_schema.tables WHERE table_type = 'BASE TABLE'
            )
            GROUP BY table_name
        ) cols;
    """)
    constraints = query("""
        SELECT json_agg(json_build_object(
            'table', source.relname, 'type', c.contype, 'target', target.relname,
            'columns', ARRAY(SELECT a.attname
                FROM unnest(c.conkey) WITH ORDINALITY k(attnum, pos)
                JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.attnum
                ORDER BY k.pos),
            'target_columns', ARRAY(SELECT a.attname
                FROM unnest(c.confkey) WITH ORDINALITY k(attnum, pos)
                JOIN pg_attribute a ON a.attrelid = c.confrelid AND a.attnum = k.attnum
                ORDER BY k.pos)
        ) ORDER BY c.conname)
        FROM pg_constraint c
        JOIN pg_class source ON source.oid = c.conrelid
        LEFT JOIN pg_class target ON target.oid = c.confrelid
        WHERE source.relnamespace = 'public'::regnamespace AND c.contype IN ('p', 'f');
    """)
    primary_keys = {c['table']: c['columns'] for c in constraints if c['type'] == 'p'}
    foreign_keys = {name: [c for c in constraints if c['type'] == 'f' and c['table'] == name] for name in TABLES}
    if set(TABLES) != set(primary_keys) or set(TABLES) != set(columns):
        raise ValueError('Список таблиц страницы расходится со схемой демонстрационной базы.')
    data = {}
    for name, primary_key in primary_keys.items():
        order = ', '.join('r."' + column + '"' for column in primary_key)
        data[name] = query(f"SELECT coalesce(json_agg(r ORDER BY {order}), '[]'::json) FROM {name} r;")
    return data, columns, primary_keys, foreign_keys


def anchor(table, row, primary_keys):
    return f'{table}-' + '_'.join(str(row[key]) for key in primary_keys[table])


def link(target, label, css=''):
    return f'<a class="{css}" href="#{escape(target)}">{escape(str(label))}</a>'


def cell_value(value):
    if value is None:
        return '<span class="null">NULL</span>'
    if isinstance(value, (dict, list, bool)):
        return escape(json.dumps(value, ensure_ascii=False))
    return escape(str(value))


def render_tables(data, columns, primary_keys, foreign_keys):
    referenced = {}
    nav = []
    groups = []
    target_rows = {}
    for rules in foreign_keys.values():
        for rule in rules:
            key = rule['target'], tuple(rule['target_columns'])
            if key not in target_rows:
                target_rows[key] = {
                    tuple(row[field] for field in key[1]): anchor(key[0], row, primary_keys)
                    for row in data[key[0]]
                }

    for group, (title, tables) in GROUPS.items():
        nav.append(link(group, title))
        groups.append(f'<section id="{group}"><h2>{title}</h2><nav aria-label="{title}">')
        groups.extend(link(name, name) for name in tables)
        groups.append('</nav>')
        for name, label in tables.items():
            rules = foreign_keys[name]
            groups.append(f'<article class="db" id="{name}"><h3>{label} <code>{name}</code>'
                          f'<span>Строк: {len(data[name])}</span></h3>')
            if name in NOTES:
                groups.append(f'<p class="table-note">{NOTES[name]}</p>')
            groups.append(f'<div class="table-scroll" tabindex="0" aria-label="{label}"><table><thead><tr>')
            for col in columns[name]:
                flags = ' · '.join(label for label, matches in [
                    ('PK', col in primary_keys[name]),
                    ('FK', any(col in rule['columns'] for rule in rules)),
                ] if matches)
                groups.append(f'<th scope="col">{col}' + (f'<small>{flags}</small>' if flags else '') + '</th>')
            groups.append('</tr></thead><tbody>')

            for row in data[name]:
                row_id = anchor(name, row, primary_keys)
                related = referenced[row_id] = {}
                per_column = {}
                for rule in sorted(rules, key=lambda rule: len(rule['columns'])):
                    values = tuple(row[col] for col in rule['columns'])
                    if None in values:
                        continue
                    key = rule['target'], tuple(rule['target_columns'])
                    target = target_rows[key][values]
                    related.setdefault(target, ', '.join(rule['columns']))
                    for col in rule['columns']:
                        per_column.setdefault(col, target)

                if name == 'audit_log' and row['entity_type'] == 'exchange_chains':
                    target = f'exchange_chains-{row["entity_id"]}'
                    per_column['entity_id'] = target
                    related[target] = 'объект аудита'

                groups.append(f'<tr id="{row_id}">')
                for col in columns[name]:
                    value = row[col]
                    if col in per_column:
                        rendered = link(per_column[col], value, 'fk')
                    elif col == 'content' and name == 'photos':
                        rendered = f'<details><summary>BYTEA, {row["size_bytes"]} Б</summary><code>{cell_value(value)}</code></details>'
                    else:
                        rendered = cell_value(value)
                    groups.append(f'<td>{rendered}</td>')
                groups.append('</tr>')
            groups.append('</tbody></table></div></article>')
        groups.append('</section>')
    return '\n'.join(nav), '\n'.join(groups), referenced


def render_tree():
    svg = (DIRECTORY / 'Большое дерево поиска обмена.svg').read_text(encoding='utf-8')
    pattern = rf'(<text [^>]*>)({"|".join(map(str, CORE_LINKS))})(</text>)'

    def with_link(match):
        opening, number, closing = match.groups()
        return (f'<a href="#possible_links-{number}" aria-label="Открыть звено {number}">'
                f'{opening[:-1]} text-decoration="underline">{number}{closing}</a>')

    tree, count = re.subn(pattern, with_link, svg)
    if count < len(CORE_LINKS):
        raise ValueError('Большое дерево не содержит все звенья демонстрационной базы.')
    return tree


PAGE = """<!doctype html>
<html lang="ru"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>КРУГ — поиск цепочек и заполненные таблицы</title>
<link rel="icon" href="data:,">
<style>
:root{font-family:system-ui,sans-serif;color:#15352e;background:#eff5f2;scroll-padding-top:10rem}
*{box-sizing:border-box}body{margin:0}main{width:min(100%,1540px);margin:auto;padding:32px clamp(16px,3vw,48px) 64px}
h1{margin:0;font-size:clamp(2rem,5vw,3.3rem);line-height:1.06}h2{margin:2.35rem 0 .65rem;font-size:clamp(1.35rem,3.5vw,1.9rem)}
p{max-width:90ch;line-height:1.55;margin:.5rem 0 .8rem}a{color:#096554;text-underline-offset:.18em}
a:focus-visible,summary:focus-visible,[tabindex="0"]:focus-visible{outline:2px solid #087a65;outline-offset:3px}
nav{display:flex;flex-wrap:wrap;gap:7px;margin:12px 0 20px}
nav a{border:1px solid #bbcec5;border-radius:5px;padding:5px 9px;text-decoration:none}
nav a:hover,.schema dd a:hover{background:#dcece4}
.scenarios{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,330px),1fr));gap:12px;margin-top:16px}
.scenarios article,.db,.schema,.query{background:#fff;border:1px solid #c7d8d0;border-radius:8px}
.scenarios article{padding:14px 16px}.scenarios h3{margin:0;font-size:1.04rem}.scenarios p{margin:.55rem 0}
.path{font-weight:650}.status{font-size:.77rem;display:inline-block;padding:2px 6px;border-radius:4px;background:#e3eee9;color:#25554a}
.cancelled{background:#f5e9da;color:#704513}.legend{color:#42645b;font-size:.93rem}
figure{margin:0}.tree-frame{overflow:auto;border:1px solid #c7d8d0;border-radius:8px;background:#f3f7f5}
.tree-frame svg{display:block;width:100%;min-width:1160px;height:auto}
.tree-frame a:hover text,.tree-frame a:focus text{fill:#003b2c;font-size:17px}
figcaption{margin:9px 0 0;line-height:1.6;font-size:.91rem;color:#3b5e54}
details summary{cursor:pointer}.schema,.query{padding:12px 15px;margin:14px 0}
.schema dl{margin:12px 0;display:grid;grid-template-columns:minmax(max-content,1fr) 3fr;gap:0}
.schema dt,.schema dd{border-top:1px solid #d9e7e0;margin:0;padding:6px 9px;overflow-wrap:anywhere}
.schema dt>a{font-weight:600}.schema dd a{display:inline-block;margin-right:.65rem}
.query pre{overflow:auto;background:#f3f7f5;border-radius:5px;padding:12px;margin-bottom:0}
#rowlinks{position:sticky;z-index:3;top:0;background:#e4f1eb;border:1px solid #b6d1c5;border-radius:0 0 8px 8px;
  box-shadow:0 4px 12px #173d2913;padding:8px 12px;max-height:9.5rem;overflow:auto;font-size:.88rem}
#rowlinks h2{font-size:.98rem;margin:0 0 .3rem}#rowlinks ul{list-style:none;display:flex;gap:4px 12px;flex-wrap:wrap;padding:0;margin:3px 0}
#rowlinks .relation-list{margin-top:4px}#rowlinks .relation-list strong{display:block}
.db{margin:12px 0 21px}.db h3{margin:0;padding:12px 14px;font-size:1rem;display:flex;align-items:baseline;gap:.65rem;flex-wrap:wrap}
.db h3 code{color:#46645a}.db h3 span{margin-left:auto;color:#526d63;font-weight:400;font-size:.85rem}
.table-note{margin:0;padding:0 14px 9px;font-size:.9rem;color:#3e5f54}
.table-scroll{overflow:auto;border-radius:0 0 7px 7px}table{border-collapse:collapse;width:100%;font-size:.88rem}
th,td{text-align:left;padding:8px 11px;white-space:nowrap;border-bottom:1px solid #dce8e2}
td:first-child,th:first-child{position:sticky;left:0;box-shadow:1px 0 #d5e4dc}
td:first-child{background:inherit}
th{background:#163b33;color:white;font-family:monospace}th small{display:block;color:#c1e4d6;margin-top:2px}
tbody tr{background:#fff}tbody tr:nth-child(even){background:#f4f8f6}tbody tr:hover{background:#edf7f1}
tbody tr.related{background:#dff1e9}tbody tr:target{background:#c9ebdd;outline:2px solid #087a65;outline-offset:-2px}
.null{color:#536b60;font-family:monospace}.fk{font-weight:650}td details code{display:block;max-width:280px;white-space:normal;overflow-wrap:anywhere}
footer{margin-top:2.5rem;padding-top:.7rem;border-top:1px solid #bdcfc8;font-size:.91rem}
@media(max-width:620px){main{padding-top:22px}.schema dl{display:block}.schema dd{border-top:0;padding-top:0}#rowlinks{max-height:8rem}}
</style>
</head><body><main>
<header>
<h1>Как «КРУГ» находит обмен</h1>
<p>Четыре вещи, пять возможных звеньев и два предложения. Проследите путь от желания в каталоге до конкретных строк цепочки и передачи вещи.</p>
<nav aria-label="Разделы страницы"><a href="#overview">Предложения 501 и 502</a><a href="#search-tree">Дерево поиска</a>
<a href="#schema">Карта таблиц</a>@@NAV@@</nav>
</header>
<div id="rowlinks" aria-live="polite" hidden></div>
<section id="overview">
<h2>Два предложения из одной исходной вещи</h2>
<p>Аня предлагает <a href="#items-101">куртку 101</a>. Она готова получить
<a href="#wishes-201">конкретные наушники</a> или <a href="#wishes-202">настольную игру из категории</a>.
Стрелка читается как «что предлагают → что хотят получить».</p>
<div class="scenarios">
<article><h3><a href="#exchange_chains-501">Цепочка 501</a> <span class="status cancelled">Отменена</span></h3>
<p class="path"><a href="#items-101">101 Куртка</a> → <a href="#items-102">102 Наушники</a> →
<a href="#items-103">103 Рюкзак</a> → <a href="#items-101">101</a></p>
<p>Звенья <a href="#chain_links-501_417">417</a>, <a href="#chain_links-501_432">432</a> и
<a href="#chain_links-501_405">405</a> остались в истории. После <a href="#chain_participants-501_2">отказа Бориса</a>
вещи освободились из резерва.</p>
</article>
<article><h3><a href="#exchange_chains-502">Цепочка 502</a> <span class="status">Подтверждена</span></h3>
<p class="path"><a href="#items-101">101 Куртка</a> → <a href="#items-104">104 Настольная игра</a> →
<a href="#items-101">101</a></p>
<p>После повторного подбора создано новое предложение из звеньев <a href="#chain_links-502_489">489</a> и
<a href="#chain_links-502_462">462</a>. Оба участника согласились, поэтому созданы <a href="#transfers">две передачи</a>.
Выдача ещё впереди.</p>
</article>
</div>
<details class="query"><summary>Как восстановить цикл по строкам базы</summary>
<p>Для 501 из <code>chain_links</code> берём только три звена этого предложения. Первую вещь выбираем для показа.
После <a href="#possible_links-417">417</a> мы на вещи 102, значит ищем звено, в котором предлагают 102.
Это <a href="#possible_links-432">432</a>. Из него попадаем на 103, а <a href="#possible_links-405">405</a>
возвращает к 101. Состав хранится без порядковых номеров.</p>
<pre><code>SELECT possible_link_id, offered_item_id, desired_item_id
FROM v_chain_links
WHERE chain_id = 501;</code></pre>
</details>
</section>
<section id="search-tree">
<h2>Дерево поиска замкнутых вариантов</h2>
<p>Когда куртка становится доступной после модерации или её резерв снимается, система ищет для неё подходящие обмены.
На каждом шаге проверяются желание владельца и допуск в 20 баллов между оценками вещей. Из одной вещи может выходить
несколько звеньев. Поиск продолжает каждую ветку отдельно. Запуск от 101 находит циклы с курткой. Для обменов, где куртки нет, нужны другие стартовые вещи.</p>
<figure>
<div class="tree-frame" tabindex="0" aria-label="Дерево поиска с горизонтальной прокруткой">@@TREE@@</div>
<figcaption>
<a href="Большое дерево поиска обмена.svg">Открыть дерево в полном размере</a>.
Возврат к 101 замыкает ветку. Тупик или повтор другой вещи останавливает её.
Зелёная ветка показывает вариант, выбранный для предложения 501. Другие найденные циклы остаются кандидатами.
</figcaption>
</figure>
<p class="legend">Дерево показывает расширенный каталог из 12 вещей. В таблицах ниже загружен сценарий с четырьмя вещами.
Подчёркнутые номера в дереве открывают пять общих звеньев. Остальные номера относятся к расширенному примеру.</p>
</section>
<section id="schema"><h2>Заполненные таблицы PostgreSQL</h2>
<p>Нажмите на значение внешнего ключа, чтобы перейти к строке. Панель выбранной записи показывает все её ссылки, включая
составные ключи, и записи, которые на неё ссылаются. PK — первичный ключ, FK — внешний ключ, NULL — значение отсутствует.</p>
<details class="schema"><summary>Карта таблиц и внешних ключей</summary>@@SCHEMA@@</details>
<p><a href="../ER Crow’s Foot — цепочки без версий/00_общая_модель.svg">Открыть общую ER-диаграмму Crow’s Foot</a></p>
</section>
@@GROUPS@@
<footer>Данные взяты из
<a href="../Даталогическая модель — цепочки без версий/02_пример_обмена.sql">учебного SQL-сценария</a> и
<a href="Дополнительные данные.sql">дополнительных записей</a> для ролей, приёмки, расчётов и споров.</footer>
</main>
<script>
const references = @@REFERENCES@@;
const inbound = {};
for (const [source, targets] of Object.entries(references)) {
  for (const [target, fields] of Object.entries(targets)) (inbound[target] ??= {})[source] = fields;
}
const bar = document.getElementById('rowlinks');
function addLinks(label, entries) {
  if (!entries.length) return;
  const section = document.createElement('div');
  section.className = 'relation-list';
  const heading = document.createElement('strong');
  heading.textContent = label;
  section.append(heading);
  const list = document.createElement('ul');
  for (const [target, fields] of entries) {
    const row = document.getElementById(target);
    row.classList.add('related');
    const item = document.createElement('li');
    const link = document.createElement('a');
    link.href = '#' + target;
    link.textContent = target;
    link.title = fields;
    item.append(link);
    list.append(item);
  }
  section.append(list);
  bar.append(section);
}
function selectRow() {
  document.querySelectorAll('.related').forEach(row => row.classList.remove('related'));
  const row = document.getElementById(location.hash.slice(1));
  bar.hidden = row?.tagName !== 'TR';
  bar.replaceChildren();
  if (bar.hidden) return;
  const heading = document.createElement('h2');
  heading.textContent = 'Запись ' + row.id;
  bar.append(heading);
  addLinks('Куда ссылается', Object.entries(references[row.id] ?? {}));
  addLinks('Какие записи ссылаются сюда', Object.entries(inbound[row.id] ?? {}));
}
window.addEventListener('hashchange', selectRow);
selectRow();
</script>
</body></html>
"""


def main():
    data, columns, primary_keys, foreign_keys = load_database()
    nav, groups, references = render_tables(data, columns, primary_keys, foreign_keys)
    schema = ['<dl>']
    for table in TABLES:
        targets = sorted({fk['target'] for fk in foreign_keys[table]})
        connections = ''.join(link(target, target) for target in targets)
        schema.append(f'<dt>{link(table, table)}</dt><dd>{connections or "Без внешних ключей"}</dd>')
    schema.append('</dl>')
    page = PAGE
    content = {
        'NAV': nav,
        'GROUPS': groups,
        'TREE': render_tree(),
        'SCHEMA': ''.join(schema),
        'REFERENCES': json.dumps(references, ensure_ascii=False).replace('<', '\\u003c'),
    }
    for placeholder, value in content.items():
        page = page.replace(f'@@{placeholder}@@', value)
    (DIRECTORY / 'Заполненные таблицы.html').write_text(page, encoding='utf-8')


if __name__ == '__main__':
    main()
