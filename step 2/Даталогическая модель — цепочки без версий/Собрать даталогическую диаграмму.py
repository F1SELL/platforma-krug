"""Generate an editable draw.io layout and an SVG preview from model.dbml."""

from collections import Counter, defaultdict
from dataclasses import dataclass
from heapq import heappop, heappush
from itertools import count, pairwise
from pathlib import Path
import re
from xml.etree import ElementTree as ET


DIRECTORY = Path(__file__).resolve().parent
UNIT = 8
CARD = 47
GUTTER = 23
SIDE = 10
HEADER = 4
GROUPS = (
    ('Участники и счета', '#28646b', ('roles', 'participant_roles', 'participants', 'participant_email_verifications',
                                       'accounts', 'ledger_entries')),
    ('Каталог и звенья', '#37689b', ('categories', 'items', 'wishes', 'possible_links', 'chain_links')),
    ('Согласование и логистика', '#845b35', ('exchange_chains', 'chain_participants', 'pickup_points',
                                            'transfers', 'shipments', 'item_reservations')),
    ('Споры, приёмка и аудит', '#765279', ('photos', 'link_intake_records', 'disputes', 'appeal_votes', 'audit_log')),
)
DETAILS = (
    ('Участники и каталог', (
        ('roles', 'participant_roles', 'participant_email_verifications'),
        ('pickup_points', 'participants'),
        ('categories', 'items', 'wishes'),
    ), ('participants', 'participant_roles', 'participant_email_verifications', 'categories', 'items', 'wishes')),
    ('Подбор и согласование', (
        ('participants', 'wishes', 'items'),
        ('exchange_chains', 'chain_participants'),
        ('possible_links', 'chain_links', 'item_reservations'),
    ), ('possible_links', 'chain_links', 'chain_participants', 'item_reservations')),
    ('Передачи и перевозка', (
        ('chain_links', 'chain_participants'),
        ('possible_links', 'items', 'transfers'),
        ('participants', 'link_intake_records', 'pickup_points', 'shipments'),
    ), ('transfers', 'shipments', 'link_intake_records')),
    ('Споры, баллы, фото и аудит', (
        ('roles', 'participants', 'accounts', 'ledger_entries'),
        ('audit_log', 'exchange_chains', 'transfers', 'items'),
        ('appeal_votes', 'disputes', 'photos'),
    ), ('accounts', 'ledger_entries', 'disputes', 'appeal_votes', 'photos', 'audit_log')),
)


@dataclass(frozen=True)
class Key:
    table: str
    fields: tuple[str, ...]

    @property
    def label(self):
        return ', '.join(self.fields)


@dataclass(frozen=True)
class Relation:
    id: int
    source: Key
    target: Key

    @property
    def title(self):
        def display(key):
            fields = f'({key.label})' if len(key.fields) > 1 else key.label
            return f'{key.table}.{fields}'
        return f'{display(self.source)} → {display(self.target)}'


@dataclass
class Row:
    id: str
    key: Key
    label: str
    info: str
    y: int
    height: int
    compound: bool = False


@dataclass
class Card:
    name: str
    x: int
    y: int
    height: int
    rows: dict[Key, Row]


@dataclass(frozen=True)
class Port:
    row: Row
    x: int
    y: int
    side: int

    @property
    def origin(self):
        return self.x, self.y

    @property
    def lead(self):
        return self.x + self.side * 3, self.y


@dataclass
class Route:
    relation: Relation
    source: Port
    target: Port
    points: list[tuple[int, int]]


@dataclass
class Sheet:
    name: str
    width: int
    height: int
    cards: dict[str, Card]
    routes: list[Route]
    columns: tuple[str, ...]


def parse_dbml(path):
    tables = {}
    primary_keys = {}
    unique_keys = set()
    relations = []
    table = None
    for line in path.read_text().splitlines():
        if match := re.match(r'^Table (\w+) \{$', line):
            table = match[1]
            tables[table] = {}
        elif line == '}':
            table = None
        elif table and (match := re.match(r'^  (\w+) ([^ ]+)(?: \[(.*)\])?$', line)):
            field, data_type, flags = match.groups()
            if field == 'indexes':
                continue
            flags = flags or ''
            tables[table][field] = (data_type, flags)
            if flags.startswith('pk'):
                primary_keys[table] = (field,)
                unique_keys.add(Key(table, (field,)))
            elif re.match(r'^(?:not null, )?unique(?:,|$)', flags):
                unique_keys.add(Key(table, (field,)))
        elif table and (match := re.match(r'^    \(([^()]+)\) \[(pk|unique)\]$', line)):
            fields = tuple(field.strip() for field in match[1].split(','))
            if match[2] == 'pk':
                primary_keys[table] = fields
            unique_keys.add(Key(table, fields))
        elif match := re.match(r'^Ref: (\w+)\.(\([^)]+\)|\w+) > (\w+)\.(\([^)]+\)|\w+) ', line):
            source, src_fields, target, dst_fields = match.groups()
            relations.append(Relation(
                len(relations) + 1,
                Key(source, tuple(x.strip() for x in src_fields.strip('()').split(','))),
                Key(target, tuple(x.strip() for x in dst_fields.strip('()').split(','))),
            ))

    assert len(relations) == sum(line.startswith('Ref: ') for line in path.read_text().splitlines())
    for relation in relations:
        for key in (relation.source, relation.target):
            assert all(field in tables[key.table] for field in key.fields), relation
        assert relation.target in unique_keys, relation
    return tables, primary_keys, unique_keys, relations


def cardinalities(relations, fields, primary_keys, unique_keys):
    # A possible link fixes the desired item. The reservation PK allows that item once.
    unique = unique_keys | {Key('item_reservations', ('possible_link_id',))}
    result = {}
    for relation in relations:
        source = relation.source
        at_most_one_child = any(
            key.table == source.table and set(key.fields).issubset(source.fields)
            for key in unique
        )
        mandatory_parent = all(
            field in primary_keys[source.table] or 'not null' in fields[source.table][field][1]
            for field in source.fields
        )
        result[relation.id] = (
            'ERzeroToOne' if at_most_one_child else 'ERzeroToMany',
            'ERmandOne' if mandatory_parent else 'ERzeroToOne',
        )
    return result


def layout(columns, relations, fields, primary_keys, unique_keys, all_relations=None):
    all_names = [name for column in columns for name in column]
    col = {name: index for index, column in enumerate(columns) for name in column}
    order = {name: index for index, column in enumerate(columns) for name in column}
    sides = {}
    occupancy = Counter()
    # Left-to-right links use facing sides. Same-column links use a freer side.
    for rel in relations:
        delta = col[rel.target.table] - col[rel.source.table]
        if delta:
            a = 1 if delta > 0 else -1
            sides[rel.id] = (a, -a)
            occupancy[rel.source.table, a] += 1
            occupancy[rel.target.table, -a] += 1
    for rel in relations:
        if rel.id not in sides:
            a, b = rel.source.table, rel.target.table
            side = min((-1, 1), key=lambda s: occupancy[a, s] + occupancy[b, s])
            sides[rel.id] = (side, side)
            occupancy[a, side] += 1
            occupancy[b, side] += 1

    ends = defaultdict(list)
    for rel in relations:
        entries = ((rel.source, rel.target, sides[rel.id][0], 0),
                   (rel.target, rel.source, sides[rel.id][1], 1))
        for key, other, side, end in entries:
            ends[key, side].append((col[other.table], order[other.table], rel.id, end))

    def row_height(key):
        lanes = max(len(ends[key, -1]), len(ends[key, 1]), 1)
        return max(3, lanes + 1)

    known_fks = relations if all_relations is None else all_relations
    source_fields = {key for rel in known_fks for key in
                     (Key(rel.source.table, (field,)) for field in rel.source.fields)}
    target_fields = {key for rel in relations for key in (rel.source, rel.target) if len(key.fields) > 1}
    source_compound = {rel.source for rel in known_fks if len(rel.source.fields) > 1}
    cards = {}
    ports = {}
    for ci, column in enumerate(columns):
        x = SIDE + ci * (CARD + GUTTER)
        y = 18
        for name in column:
            keys = [Key(name, (field,)) for field in fields[name]]
            pk = Key(name, primary_keys[name])
            if len(pk.fields) > 1:
                target_fields.add(pk)
            keys.extend(sorted((k for k in target_fields if k.table == name), key=lambda key: key.fields))
            rows = {}
            row_y = y + HEADER
            for index, key in enumerate(keys):
                height = row_height(key)
                compound = len(key.fields) > 1
                flags = []
                if compound:
                    if len(key.label) > 48:
                        label = '(' + ', '.join(key.fields[:-1]) + ',\n' + key.fields[-1] + ')'
                        height = max(4, height)
                    else:
                        label = f'({key.label})'
                    if key == pk:
                        flags.append('PK')
                    elif key in unique_keys:
                        flags.append('UQ')
                    if key in source_compound:
                        flags.append('FK')
                    info = ' / '.join(flags)
                else:
                    label = key.fields[0]
                    data_type, annotations = fields[name][label]
                    if label in pk.fields:
                        flags.append('PK')
                    elif key in unique_keys:
                        flags.append('UQ')
                    if key in source_fields:
                        flags.append('FK')
                    if label not in pk.fields and 'not null' not in annotations:
                        flags.append('NULL')
                    info = data_type + ('  ·  ' + ' '.join(flags) if flags else '')
                row = Row(f'{name}:{index}', key, label, info, row_y, height, compound)
                rows[key] = row
                for side in (-1, 1):
                    lanes = sorted(ends[key, side])
                    start = row_y + (height - len(lanes) + 1) // 2
                    for slot, (_, _, rel_id, end) in enumerate(lanes):
                        ports[rel_id, end] = Port(row, x if side < 0 else x + CARD, start + slot, side)
                row_y += height
            cards[name] = Card(name, x, y, row_y - y, rows)
            y = row_y + 7

    assert set(all_names) == set(cards)
    return cards, ports


def compress(points):
    output = [points[0]]
    previous = None
    for a, b in pairwise(points):
        direction = (b[0] - a[0], b[1] - a[1])
        if previous is not None and direction != previous:
            output.append(a)
        previous = direction
    return output + [points[-1]]


def route_all(cards, ports, relations, *, long_first=False, cross_cost=36):
    width = max(card.x for card in cards.values()) + CARD + SIDE
    height = max(card.y + card.height for card in cards.values()) + SIDE
    blocked = {(x, y) for c in cards.values()
               for x in range(c.x - 1, c.x + CARD + 2)
               for y in range(c.y - 1, c.y + c.height + 2)}
    protected = {port.lead: rid for (rid, _), port in ports.items()}
    protected.update({(p.x + 2 * p.side, p.y): rid for (rid, _), p in ports.items()})
    used = defaultdict(int)
    routes = []

    for relation in sorted(relations, key=lambda rel: (
        rel.source.table == rel.target.table,
        (-1 if long_first else 1) * (abs(ports[rel.id,0].x - ports[rel.id,1].x)
                                    + abs(ports[rel.id,0].y - ports[rel.id,1].y)),
        rel.id,
    )):
        source, target = ports[relation.id, 0], ports[relation.id, 1]
        start_x, start_y = source.lead
        end_x, end_y = target.lead
        start = (start_x, start_y, 1)
        serial = count()
        queue = [(abs(start_x-end_x) + abs(start_y-end_y), 0, next(serial), start)]
        prices = {start: 0}
        parents = {}
        node = None

        while queue:
            _, cost, _, state = heappop(queue)
            x, y, axis = state
            if cost != prices[state]:
                continue
            if (x, y) == target.lead:
                node = state
                break
            for dx, dy, new_axis in ((1,0,1),(-1,0,1),(0,1,2),(0,-1,2)):
                nx, ny = x + dx, y + dy
                place = (nx, ny)
                if (not 2 <= nx < width - 2 or not 15 <= ny < height - 2 or place in blocked
                    or protected.get(place, relation.id) != relation.id):
                    continue
                here = used.get(place, 0)
                shared_edge = here & new_axis and used.get((x,y),0) & new_axis
                if shared_edge:
                    continue
                extra = 1 + (7 if axis != new_axis else 0)
                if here:
                    extra += 2 * cross_cost if here & new_axis else cross_cost
                else:
                    extra += 2 * bool(used.get((nx + dy, ny + dx), 0) & new_axis)
                    extra += 2 * bool(used.get((nx - dy, ny - dx), 0) & new_axis)
                new_cost = cost + extra
                neighbor = (nx, ny, new_axis)
                if new_cost >= prices.get(neighbor, 1e9):
                    continue
                prices[neighbor] = new_cost
                parents[neighbor] = state
                estimate = abs(nx - end_x) + abs(ny - end_y)
                heappush(queue, (new_cost + estimate, new_cost, next(serial), neighbor))
        if node is None:
            raise RuntimeError(f'Cannot route {relation.title}')

        points = [node[:2]]
        while node != start:
            node = parents[node]
            points.append(node[:2])
        points.reverse()
        points = [source.origin, (source.x + source.side, source.y),
                  (source.x + 2*source.side, source.y), *points,
                  (target.x + 2*target.side, target.y), (target.x + target.side, target.y), target.origin]
        for (x,y), (nx,ny) in pairwise(points):
            axis = 1 if x != nx else 2
            used[x,y] |= axis
            used[nx,ny] |= axis
        routes.append(Route(relation, source, target, compress(points)))
    return width, height, routes


def text(parent, value, x, y, **style):
    el = ET.SubElement(parent, 'text', {'x':str(x),'y':str(y), **style})
    el.text = value
    return el


def svg_rect(parent, x, y, width, height, **style):
    ET.SubElement(parent, 'rect', {'x':str(x),'y':str(y),'width':str(width),'height':str(height), **style})


def intersections(routes):
    segments = []
    for route in routes:
        for (x,y),(bx,by) in pairwise(route.points):
            segments.append((route.relation.id,x,y,bx,by))
    crossings = {}
    for i, (rid, x, y, bx, by) in enumerate(segments):
        for sid, sx, sy, ex, ey in segments[:i]:
            if rid == sid:
                continue
            if y == by and sx == ex and min(x,bx) < sx < max(x,bx) and min(sy,ey) < y < max(sy,ey):
                crossings[sx,y] = (rid, 1)
            elif x == bx and sy == ey and min(sx,ex) < x < max(sx,ex) and min(y,by) < sy < max(y,by):
                crossings[x,sy] = (rid, 2)
    return crossings


def bridge_path(route, crossings):
    """Trace the connector and return its arcs for the white line-jump casing."""
    points = [(x * UNIT, y * UNIT) for x, y in route.points]
    commands = [f'M {points[0][0]},{points[0][1]}']
    arcs = []

    for start, end in pairwise(points):
        horizontal = start[1] == end[1]
        axis = 0 if horizontal else 1
        direction = 1 if end[axis] > start[axis] else -1
        length = abs(end[axis] - start[axis])
        positions = sorted(
            (point[axis] * UNIT - start[axis]) * direction
            for point, crossing_axis in crossings
            if crossing_axis == axis + 1 and point[1 - axis] * UNIT == start[1 - axis]
            and 0 < (point[axis] * UNIT - start[axis]) * direction < length
        )

        def along(distance):
            point = list(start)
            point[axis] += direction * distance
            return f'{point[0]:g},{point[1]:g}'

        for previous, position, following in zip([0, *positions], positions, [*positions[1:], length]):
            radius = min(5.8, (position - previous) * 0.44, (following - position) * 0.44)
            rise = min(4.6, radius)
            rx, ry = (radius, rise) if horizontal else (rise, radius)
            begin, finish = along(position - radius), along(position + radius)
            arc = f'A {rx:g},{ry:g} 0 0 {int(direction > 0)} {finish}'
            commands.extend((f'L {begin}', arc))
            arcs.append(f'M {begin} {arc}')
        commands.append(f'L {end[0]},{end[1]}')

    return ' '.join(commands), arcs


def crow_foot(parent, x, y, side, marker, color):
    def at(offset):
        return x + side * offset

    def bar(offset):
        ET.SubElement(group,'path',{'d':f'M {at(offset)},{y-3} v 6','fill':'none'})

    group = ET.SubElement(parent,'g',{'class':'cardinality','data-marker':marker,
                                         'stroke':color,'stroke-width':'1.4','stroke-linecap':'round'})
    if marker == 'ERzeroToMany':
        ET.SubElement(group,'path',{'d':f'M {at(3)},{y-3} L {at(10)},{y} L {at(3)},{y+3}',
                                    'fill':'none'})
    else:
        bar(4)

    if marker == 'ERmandOne':
        bar(11)
    else:
        ET.SubElement(group,'circle',{'cx':str(at(16 if marker == 'ERzeroToMany' else 12)),
                                     'cy':str(y),'r':'2.65','fill':'white'})


def svg(sheet, colors, limits, output):
    root = ET.Element('svg', {'xmlns':'http://www.w3.org/2000/svg',
                              'viewBox':f'0 0 {sheet.width*UNIT} {sheet.height*UNIT}',
                              'width':str(sheet.width*UNIT),'height':str(sheet.height*UNIT),
                              'role':'img','aria-label':'Даталогическая модель платформы КРУГ'})
    ET.SubElement(root, 'title').text = 'Даталогическая модель платформы «КРУГ»'
    svg_rect(root, 0,0,sheet.width*UNIT,sheet.height*UNIT,fill='#ffffff')
    ink = {'font-family':'Arial, sans-serif','fill':'#25333b'}
    title_group = ET.SubElement(root,'g',ink)
    text(title_group, 'Даталогическая модель «КРУГ»', SIDE*UNIT, 38, **{'font-size':'23','font-weight':'700'})
    text(title_group, 'Crow’s Foot · PK — первичный ключ · FK — внешний ключ · UQ — уникальный ключ · NULL — поле необязательно',
         SIDE*UNIT, 62, **{'font-size':'13'})
    for i, heading in enumerate(sheet.columns):
        x = (SIDE + i*(CARD+GUTTER))*UNIT
        text(title_group, heading, x, 111, **{'font-size':'14','font-weight':'700','fill':GROUPS[i][1]})

    for offset, marker, label in ((0,'ERmandOne','ровно один'),
                                  (127,'ERzeroToOne','ноль или один'),
                                  (276,'ERzeroToMany','ноль или много')):
        x = SIDE * UNIT + offset
        ET.SubElement(title_group,'path',{'d':f'M {x},79 h 23','stroke':'#25333b','stroke-width':'1.4'})
        crow_foot(title_group,x,79,1,marker,'#25333b')
        text(title_group,label,x+30,83,**{'font-size':'12'})
    text(title_group,'Дуга — пересечение линий',SIDE*UNIT+432,83,**{'font-size':'12','fill':'#4a5d66'})
    crossing_map = defaultdict(list)
    for point, (rid, axis) in intersections(sheet.routes).items():
        crossing_map[rid].append((point, axis))

    ET.SubElement(root,'style').text = '.relation:hover path.visible { stroke-width: 4; }'
    for route in sheet.routes:
        rel = route.relation
        color = colors[rel.source.table]
        track, arcs = bridge_path(route, crossing_map[rel.id])
        group = ET.SubElement(root, 'g', {'id':f'fk-{rel.id}','class':'relation'})
        ET.SubElement(group, 'title').text = rel.title
        ET.SubElement(group,'path',{'fill':'none','stroke':'transparent','stroke-width':'9',
                                    'pointer-events':'stroke','d':track})
        for arc in arcs:
            ET.SubElement(group, 'path', {'class':'bridge-casing','d':arc,'fill':'none',
                                           'stroke':'white','stroke-width':'5','pointer-events':'none'})
        ET.SubElement(group,'path',{'class':'visible','d':track,'fill':'none','stroke':color,
                                     'stroke-width':'1.5','stroke-linejoin':'round'})
        for port, marker in zip((route.source, route.target), limits[rel.id]):
            crow_foot(group, port.x*UNIT, port.y*UNIT, port.side, marker, color)

    for card in sheet.cards.values():
        x, y = card.x*UNIT, card.y*UNIT
        group = ET.SubElement(root,'g',{'id':card.name,**ink})
        svg_rect(group,x,y,CARD*UNIT,card.height*UNIT,fill='white')
        svg_rect(group,x,y,CARD*UNIT,HEADER*UNIT,fill='#e8edf0')
        text(group, card.name, x+12, y+21, **{'font-size':'15','font-weight':'700'})
        for row in card.rows.values():
            top, h = row.y*UNIT, row.height*UNIT
            if row.compound:
                svg_rect(group,x,top,CARD*UNIT,h,fill='#f2f5f6')
            ET.SubElement(group,'line',{'x1':str(x),'x2':str(x+CARD*UNIT),'y1':str(top),'y2':str(top),'stroke':'#c3cdd2'})
            lines = row.label.splitlines()
            for index,line in enumerate(lines):
                baseline = top+h/2+4+(index-(len(lines)-1)/2)*13
                text(group,line,x+10,baseline,**{'font-size':'12.2','font-weight':'700' if row.compound else '400'})
            text(group,row.info,x+CARD*UNIT-10,top+h/2+4,**{'font-size':'11.4','text-anchor':'end','fill':'#4a5d66'})
        svg_rect(group,x,y,CARD*UNIT,card.height*UNIT,fill='none',stroke='#70828c')
    ET.indent(root)
    ET.ElementTree(root).write(output,encoding='utf-8',xml_declaration=True)


def cell(root, id_, parent, *, value='', style='', x=0, y=0, width=0, height=0):
    entry = ET.SubElement(root,'mxCell',{'id':id_,'value':value,'style':style,'vertex':'1','parent':parent})
    ET.SubElement(entry,'mxGeometry',{'x':str(x*UNIT),'y':str(y*UNIT),'width':str(width*UNIT),
                                    'height':str(height*UNIT),'as':'geometry'})


def drawio(sheets, colors, limits, output):
    mx = ET.Element('mxfile', {'host':'app.diagrams.net','type':'device'})
    for index,sheet in enumerate(sheets):
        page = ET.SubElement(mx,'diagram',{'id':f'sheet-{index}','name':sheet.name})
        canvas = ET.SubElement(page,'mxGraphModel',{'grid':'1','gridSize':str(UNIT),'page':'1','pageScale':'1',
                               'pageWidth':str(sheet.width*UNIT),'pageHeight':str(sheet.height*UNIT),'background':'#ffffff'})
        root = ET.SubElement(canvas,'root')
        ET.SubElement(root,'mxCell',{'id':'0'})
        ET.SubElement(root,'mxCell',{'id':'1','parent':'0'})
        base='html=1;fontFamily=Arial;fontColor=#25333b;whiteSpace=wrap;'
        clean=base+'text;strokeColor=none;fillColor=none;align=left;'
        cell(root,'title','1',value='Даталогическая модель «КРУГ» — '+sheet.name,
             style=clean+'fontSize=22;fontStyle=1;',x=SIDE,y=1,width=140,height=4)
        cell(root,'legend','1',value='Crow’s Foot · PK — первичный · FK — внешний · UQ — уникальный · NULL — необязательное поле',
             style=clean+'fontSize=13;',x=SIDE,y=6,width=140,height=3)
        cell(root,'multiplicity','1',value='Две черты — ровно один · круг и черта — ноль или один · круг и лапка — ноль или много',
             style=clean+'fontSize=12;',x=SIDE,y=9,width=140,height=2)
        for i,heading in enumerate(sheet.columns):
            cell(root,f'heading{i}','1',value=heading,style=clean+'fontSize=14;fontStyle=1;',
                 x=SIDE+i*(CARD+GUTTER),y=11,width=CARD,height=4)
        for card in sheet.cards.values():
            cell(root,card.name,'1',style='group;html=1;container=1;collapsible=0;',x=card.x,y=card.y,width=CARD,height=card.height)
            cell(root,card.name+'_header',card.name,value=card.name,
                 style=base+'align=left;spacingLeft=12;fontSize=15;fontStyle=1;fillColor=#e8edf0;strokeColor=#70828c;',
                 width=CARD,height=HEADER)
            for row in card.rows.values():
                fill = '#f2f5f6' if row.compound else '#ffffff'
                row_style=base+f'align=left;spacingLeft=10;fontSize=12;fillColor={fill};strokeColor=#c3cdd2;'
                cell(root,row.id,card.name,value=row.label.replace("\n","<br>"),style=row_style,x=0,y=row.y-card.y,width=CARD,height=row.height)
                cell(root,row.id+'-type',row.id,value=row.info,
                     style=clean+'connectable=0;align=right;spacingRight=10;fontSize=11;fontColor=#4a5d66;',
                     x=22,y=0,width=25,height=row.height)
        for route in sheet.routes:
            rel=route.relation
            src,dst=route.source,route.target
            color=colors[rel.source.table]
            start_marker, end_marker = limits[rel.id]
            style=('noEdgeStyle=1;orthogonal=1;rounded=0;html=1;startFill=0;endFill=0;startSize=5;endSize=5;'
                   f'startArrow={start_marker};endArrow={end_marker};'
                   f'strokeColor={color};strokeWidth=1.5;jumpStyle=arc;jumpSize=8;'
                   f'exitX={int(src.side>0)};exitY={(src.y-src.row.y)/src.row.height};exitPerimeter=0;'
                   f'entryX={int(dst.side>0)};entryY={(dst.y-dst.row.y)/dst.row.height};entryPerimeter=0;')
            obj=ET.SubElement(root,'object',{'id':f'fk-{rel.id}','label':'','tooltip':rel.title})
            edge=ET.SubElement(obj,'mxCell',{'edge':'1','source':src.row.id,'target':dst.row.id,'parent':'1','style':style})
            geo=ET.SubElement(edge,'mxGeometry',{'relative':'1','as':'geometry'})
            points=ET.SubElement(geo,'Array',{'as':'points'})
            for x,y in route.points[1:-1]:
                ET.SubElement(points,'mxPoint',{'x':str(x*UNIT),'y':str(y*UNIT)})
    ET.indent(mx)
    ET.ElementTree(mx).write(output,encoding='utf-8',xml_declaration=True)


def main():
    fields, pk, unique, relations = parse_dbml(DIRECTORY/'model.dbml')
    colors = {name:color for _,color,names in GROUPS for name in names}
    assert set(colors) == set(fields)
    spec = [('Общая схема', tuple(group[2] for group in GROUPS), relations, tuple(group[0] for group in GROUPS))]
    for title,columns,sources in DETAILS:
        selected=[rel for rel in relations if rel.source.table in sources]
        present=set(name for column in columns for name in column)
        assert all(rel.source.table in present and rel.target.table in present for rel in selected), title
        spec.append((title, columns, selected, ()))
    assert Counter(rel.id for _,_,rels,_ in spec[1:] for rel in rels) == Counter(rel.id for rel in relations)

    sheets=[]
    for title,columns,rels,headings in spec:
        cards,ports=layout(columns,rels,fields,pk,unique,relations)
        if headings:
            width,height,routes=route_all(cards,ports,rels,cross_cost=164)
        else:
            options=[]
            for long_first, penalty in ((False,36),(False,90),(False,160),(True,90)):
                try:
                    options.append(route_all(cards,ports,rels,long_first=long_first,cross_cost=penalty))
                except RuntimeError:
                    continue
            width,height,routes=min(options,key=lambda result: (
                len(intersections(result[2])),sum(len(route.points) for route in result[2])
            ))
        sheet=Sheet(title,width,height,cards,routes,headings)
        sheets.append(sheet)
        print(f'{title}: {len(cards)} таблиц, {len(routes)} связей, {len(intersections(routes))} пересечений',flush=True)
    limits=cardinalities(relations,fields,pk,unique)
    drawio(sheets,colors,limits,DIRECTORY/'Даталогическая схема.drawio')
    svg(sheets[0],colors,limits,DIRECTORY/'Даталогическая схема.svg')


if __name__ == '__main__':
    main()
