"""Build the optional Avito catalog input for the transactional SQL seed."""
import base64
from collections import defaultdict
import csv
import io
import random
import re
from contextlib import contextmanager
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from pathlib import Path
from zipfile import ZipFile

# IDs are reserved for this dataset. Keep the original Russian category names.
CATEGORY_NAMES = (
    'Одежда, обувь, аксессуары', 'Детская одежда и обувь',
    'Товары для детей и игрушки', 'Мебель и интерьер', 'Бытовая техника',
    'Посуда и товары для кухни', 'Телефоны', 'Товары для компьютера',
    'Аудио и видео', 'Игры, приставки и программы', 'Ноутбуки',
    'Планшеты и электронные книги', 'Фототехника', 'Спорт и отдых',
    'Коллекционирование', 'Книги и журналы', 'Велосипеды',
    'Музыкальные инструменты', 'Часы и украшения',
    'Охота и рыбалка',
)
CATEGORIES = {name: 200 + index for index, name in enumerate(CATEGORY_NAMES)}
CONTACT = re.compile(
    r'https?://\S+|www\.\S+|[\w.+-]+@[\w.-]+\.[a-zа-я]{2,}|'
    r'(?<!\d)(?:\+?7|8)[\s().-]*\d{3}[\s().-]*\d{3}[\s().-]*\d{2}[\s().-]*\d{2}(?!\d)',
    re.IGNORECASE,
)


@dataclass(frozen=True)
class Listing:
    external_id: str
    image: str
    category: str
    title: str
    description: str
    condition: str
    price: Decimal


def clean(text):
    return CONTACT.sub('[контакт скрыт]', text.replace('\x00', '')).strip()


@contextmanager
def open_csv(path):
    if path.suffix.lower() == '.zip':
        with ZipFile(path) as archive:
            names = [name for name in archive.namelist() if name.lower().endswith('.csv')]
            if len(names) != 1:
                raise ValueError('CSV ZIP должен содержать один CSV-файл.')
            with archive.open(names[0]) as raw, io.TextIOWrapper(raw, encoding='utf-8-sig', newline='') as stream:
                yield stream
    else:
        with path.open(encoding='utf-8-sig', newline='') as stream:
            yield stream


def sample_listings(csv_path, images, limit, rng):
    """Reservoir sample of usable listings, without unpacking the image archive."""
    sample = []
    eligible = 0
    with open_csv(csv_path) as stream:
        reader = csv.DictReader(stream)
        required = {'item_id', 'image', 'category_name', 'title', 'description', 'price'}
        if not required.issubset(reader.fieldnames or ()):
            raise ValueError('CSV не содержит ожидаемые столбцы Avito.')
        for row in reader:
            category = row['category_name']
            image = row['image']
            if category not in CATEGORIES or image not in images:
                continue
            try:
                price = Decimal(row['price'])
                if not price.is_finite() or not 0 < price <= Decimal('9999999999.99'):
                    continue
                price = price.quantize(Decimal('0.01'))
                if price == 0:
                    continue
            except InvalidOperation:
                continue
            title = clean(row['title'])[:200]
            if not title or not row['item_id']:
                continue
            description = clean(row['description'])
            condition = 'NEW' if re.match(r'^нов(ый|ая|ое|ые)\b', title, re.IGNORECASE) else 'USED'
            listing = Listing(row['item_id'], image, category, title, description, condition, price)
            eligible += 1
            if len(sample) < limit:
                sample.append(listing)
            else:
                index = rng.randrange(eligible)
                if index < limit:
                    sample[index] = listing
    unique = {}
    seen_images = set()
    for listing in sample:
        if listing.external_id not in unique and listing.image not in seen_images:
            unique[listing.external_id] = listing
            seen_images.add(listing.image)
    print(f'Подходящих объявлений в CSV с фото из архива: {eligible:,}', flush=True)
    return list(unique.values())


def choose_items(listings, profile, rng):
    """Use unique ads for historical closed cycles and the remaining catalog."""
    catalog_count = profile['catalog_items']
    groups = [2 + (chain_id // 10) % 3 for chain_id in range(1, profile['chains'] + 1)]
    # Every bucket spans less than 20 price units. Sample across the range
    # instead of using only the cheapest listings for historical exchanges.
    buckets = defaultdict(list)
    for listing in listings:
        buckets[int(listing.price // 20)].append(listing)
    assignments = []
    used = set()
    for chain_id, count in enumerate(groups, 1):
        eligible = [bucket for bucket in buckets.values() if len(bucket) >= count]
        if not eligible:
            raise ValueError('Недостаточно объявлений для исторических цепочек с допуском 20.')
        bucket = rng.choice(eligible)
        for side in range(count):
            index = rng.randrange(len(bucket))
            listing = bucket.pop(index)
            item_id = 1000 + 2 * catalog_count + 4 * chain_id + side
            assignments.append((item_id, listing))
            used.add(listing.external_id)
    remaining = [listing for listing in listings if listing.external_id not in used]
    if len(remaining) < catalog_count:
        raise ValueError(f'Доступно {len(remaining)} уникальных объявлений для каталога, необходимо {catalog_count}.')
    assignments.extend((1000 + index, listing)
                       for index, listing in enumerate(rng.sample(remaining, catalog_count), 1))
    return sorted(assignments)


def write_avito_seed(output, csv_path, zip_path, profile, seed):
    rng = random.Random(seed)
    requested = profile['catalog_items'] + 4 * profile['chains']
    with ZipFile(zip_path) as archive:
        images = {Path(info.filename).stem: info for info in archive.infolist()
                  if Path(info.filename).suffix.lower() in ('.jpg', '.jpeg')
                  and 100 < info.file_size < 10_000_000}
        print(f'Фотографий в ZIP: {len(images):,}. Отбираю объявления…', flush=True)
        listings = sample_listings(csv_path, images, requested * 4 + 2000, rng)
        assignments = choose_items(listings, profile, rng)
        categories = sorted({entry.category for _, entry in assignments})
        with output.open('w', encoding='utf-8', newline='') as stream:
            writer = csv.writer(stream, lineterminator='\n')
            stream.write('COPY seed_avito_categories (id, name) FROM STDIN (FORMAT csv);\n')
            for category in categories:
                writer.writerow((CATEGORIES[category], category))
            stream.write('\\.\n')
            stream.write('COPY seed_avito_items (item_id, category_id, title, description, condition, price, file_name, content) FROM STDIN (FORMAT csv);\n')
            for index, (item_id, entry) in enumerate(assignments, 1):
                content = archive.read(images[entry.image])
                if not content.startswith(b'\xff\xd8'):
                    raise ValueError(f'Файл изображения {entry.image} не является JPEG.')
                filename = f'avito-{entry.external_id}-{entry.image}.jpg'
                writer.writerow((item_id, CATEGORIES[entry.category], entry.title,
                                 entry.description, entry.condition, entry.price,
                                 filename, base64.b64encode(content).decode('ascii')))
                if index % 1000 == 0:
                    print(f'Подготовлено карточек с фото: {index:,}/{len(assignments):,}', flush=True)
            stream.write('\\.\n')
        print(f'Avito: подготовлено {len(assignments):,} карточек, {len(categories)} категорий.', flush=True)
