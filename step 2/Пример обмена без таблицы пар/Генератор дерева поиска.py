"""Build an SVG search tree from a demonstration catalog. Python 3.10+, stdlib."""
from dataclasses import dataclass, field
from html import escape
from itertools import count
from pathlib import Path


@dataclass(frozen=True)
class Wish:
    category: str
    item_id: int | None = None


@dataclass(frozen=True)
class Item:
    id: int
    name: str
    category: str
    value: int
    wishes: tuple[Wish, ...]
    # The demonstration catalog has one owner per item.


CATALOG = [
    Item(101, 'Куртка', 'верхняя одежда', 100, (Wish('наушники', 102), Wish('игры'))),
    Item(102, 'Наушники', 'наушники', 110, (Wish('рюкзаки'),)),
    Item(103, 'Рюкзак', 'рюкзаки', 115, (Wish('верхняя одежда'),)),
    Item(104, 'Игра «Космос»', 'игры', 105, (Wish('верхняя одежда'),)),
    Item(105, 'Рюкзак 20 л', 'рюкзаки', 112, (Wish('книги'),)),
    Item(106, 'Игра «Остров»', 'игры', 119, (Wish('верхняя одежда'),)),
    Item(107, 'Рюкзак 25 л', 'рюкзаки', 125, (Wish('фотоаппараты'),)),
    Item(108, 'Книга «Атлас»', 'книги', 100, (Wish('верхняя одежда', 101),)),
    Item(109, 'Пальто', 'верхняя одежда', 131, (Wish('рюкзаки', 103),)),
    Item(110, 'Книга «Море»', 'книги', 116, (Wish('настольные лампы'),)),
    Item(111, 'Парка', 'верхняя одежда', 118, (Wish('ноутбуки', 112),)),
    Item(112, 'Ноутбук', 'ноутбуки', 130, (Wish('верхняя одежда', 101),)),
]
EPSILON = 20
START = 101
SELECTED = (101, 102, 103, 101)
LINK_IDS = {(101, 102): 417, (102, 103): 432, (103, 101): 405,
            (101, 104): 489, (104, 101): 462}
ITEMS = {item.id: item for item in CATALOG}


def matches(wish, item):
    return wish.category == item.category and wish.item_id in (None, item.id)


def candidate_graph():
    link_id = count(811)
    graph = {}
    for source in CATALOG:
        graph[source.id] = {}
        for target in CATALOG:
            if source.id == target.id or abs(source.value - target.value) > EPSILON:
                continue
            if any(matches(wish, target) for wish in source.wishes):
                pair = source.id, target.id
                graph[source.id][target.id] = LINK_IDS[pair] if pair in LINK_IDS else next(link_id)
    return graph


@dataclass
class Node:
    path: tuple[int, ...]
    state: str
    children: list['Node'] = field(default_factory=list)
    x: float = 0

    @property
    def id(self):
        return self.path[-1]

    @property
    def depth(self):
        return len(self.path) - 1


def search(graph, path):
    """Expand each path independently. The start may repeat only to close a cycle."""
    current = path[-1]
    if len(path) > 1 and current == path[0]:
        return Node(path, 'closed')
    if current in path[:-1]:
        return Node(path, 'repeat')
    if not graph[current]:
        return Node(path, 'dead')
    return Node(path, 'open', [search(graph, (*path, target)) for target in graph[current]])


def walk(node):
    yield node
    for child in node.children:
        yield from walk(child)


def place_tree(node, leaf_slots):
    if node.children:
        for child in node.children:
            place_tree(child, leaf_slots)
        node.x = (node.children[0].x + node.children[-1].x) / 2
    else:
        node.x = next(leaf_slots)


def blank_reason(item):
    if any(target.id != item.id and matches(wish, target)
           for wish in item.wishes for target in CATALOG):
        return 'Разница оценок выше допуска'
    return 'Нет подходящей вещи'


def render(graph, root):
    nodes = list(walk(root))
    leaves = [node for node in nodes if not node.children]
    closed = [node.path for node in leaves if node.state == 'closed']
    assert SELECTED in closed
    assert {node.state for node in leaves} == {'closed', 'dead', 'repeat'}
    column = 210
    width = column * len(leaves) + 42
    place_tree(root, (126 + column * index for index in range(len(leaves))))
    depth_max = max(node.depth for node in nodes)
    top = 160
    step = 124
    height = top + step * depth_max + 155
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
        f'viewBox="0 0 {width} {height}" role="img" aria-labelledby="title desc">',
        '<title id="title">Дерево поиска замкнутого обмена</title>',
        '<desc id="desc">Корень — куртка 101. Круги — вещи, стрелки — возможные звенья. '
        'Ветка замыкается при возврате к 101, а повтор другой вещи останавливает поиск.</desc>',
        f'<rect width="{width}" height="{height}" fill="#f3f7f5"/>',
        '<g font-family="Arial, sans-serif" fill="#15352e">',
    ]

    def text(x, y, label, size, color='#15352e', bold=False, anchor='start'):
        weight = ' font-weight="700"' if bold else ''
        parts.append(f'<text x="{x}" y="{y}" font-size="{size}" fill="{color}" '
                     f'text-anchor="{anchor}"{weight}>{escape(label)}</text>')

    def selected(node):
        return SELECTED[:len(node.path)] == node.path

    def style(node):
        if selected(node):
            return ('#0b7b5b', '#d8f1e6')
        if node.state == 'closed':
            return ('#2d677e', '#e3eff4')
        if node.state in {'dead', 'repeat'}:
            return ('#996321', '#fbefd9')
        return ('#748c85', '#fefffe')

    text(38, 45, 'Дерево поиска обмена для куртки 101', 34, bold=True)
    text(39, 76, f'{len(CATALOG)} учебных вещей · допуск {EPSILON} баллов · {len(closed)} замкнутых вариантов', 20)
    text(39, 108, 'Каждая стрелка — возможное звено: владелец верхней вещи хочет получить нижнюю.', 17)
    text(width - 38, 76, 'Зелёная ветка — выбранный обмен', 19, '#0b7b5b', True, 'end')

    for parent in nodes:
        for child in parent.children:
            x1, y1 = parent.x, top + step * parent.depth + 32
            x2, y2 = child.x, top + step * child.depth - 32
            elbow = y1 + 22
            color = '#0b7b5b' if selected(child) else '#91aaa1'
            line_width = 3 if selected(child) else 1.7
            if len(parent.children) == 1:
                d = f'M{x1},{y1} L{x2},{y2-5}'
            else:
                d = f'M{x1},{y1} V{elbow} H{x2} V{y2-5}'
            parts.append(f'<path d="{d}" fill="none" stroke="{color}" stroke-width="{line_width}" stroke-linejoin="round"/>')
            parts.append(f'<path d="M{x2},{y2} l-5,-8 h10 Z" fill="{color}"/>')
            label = str(graph[parent.id][child.id])
            text(x2 + 10, y2 - 7, label, 14, '#0b7b5b' if selected(child) else '#526963', True)

    for node in nodes:
        x, y = node.x, top + step * node.depth
        item = ITEMS[node.id]
        stroke, fill = style(node)
        if not node.depth:
            fill = '#164735'
        parts.append(f'<g><title>{escape(" → ".join(map(str,node.path)))}</title>'
                     f'<circle cx="{x}" cy="{y}" r="31" fill="{fill}" stroke="{stroke}" stroke-width="2"/>')
        text(x, y + 7, str(node.id), 20, '#ffffff' if not node.depth else stroke, True, 'middle')
        text(x, y + 49, item.name, 16, bold=True, anchor='middle') if not node.children else text(
            x + 39, y + 4, item.name, 16, bold=True)
        if node.state == 'closed':
            title = 'Выбранный цикл' if selected(node) else 'Цикл найден'
            text(x, y + 71, title, 15, stroke, True, 'middle')
            text(x, y + 90, 'Вернулись к старту 101', 13, stroke, anchor='middle')
        elif node.state == 'repeat':
            text(x, y + 71, 'Ветка остановлена', 15, stroke, True, 'middle')
            text(x, y + 90, f'{node.id} уже был на этой ветке', 13, stroke, anchor='middle')
        elif node.state == 'dead':
            text(x, y + 71, 'Тупик', 15, stroke, True, 'middle')
            text(x, y + 90, blank_reason(item), 13, stroke, anchor='middle')
        parts.append('</g>')

    text(38, height - 24, 'Выбранный маршрут   101 → 102 → 103 → 101   ·   звенья 417, 432, 405', 19, '#0b7b5b', True)
    parts.append('</g></svg>')
    return '\n'.join(parts), closed, len(nodes), len(leaves)


if __name__ == '__main__':
    graph = candidate_graph()
    svg, cycles, visits, leaves = render(graph, search(graph, (START,)))
    output = Path(__file__).with_name('Большое дерево поиска обмена.svg')
    output.write_text(svg, encoding='utf-8')
    print(f'{visits} узлов обхода, {leaves} листьев, {len(cycles)} циклов')
    for cycle in cycles:
        print(' → '.join(map(str, cycle)))
