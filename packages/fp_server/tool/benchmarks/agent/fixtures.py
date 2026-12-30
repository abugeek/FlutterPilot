"""Build an offline app. Nothing in this module installs a judge."""
import hashlib
import json
from pathlib import Path
import re
import shutil

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
TASKS = json.loads((HERE / 'tasks.json').read_text())
HN = {'author', 'phone', 'retry', 'rank', 'bookmark'}
SUITES = {'small': TASKS}
APPS = {}
for suite in ['hard', 'screen', 'unseen']:
    groups = json.loads((HERE / suite / 'tasks.json').read_text())
    SUITES[suite] = {k: v for tasks in groups.values() for k, v in tasks.items()}
    APPS.update({task: app for app, tasks in groups.items() for task in tasks})
CONTROLS = {'rank', 'bookmark', 'floor', 'stars', 'retryjob', 'venuecheck', 'partscheck'}
SCREEN = SUITES['screen']
UNSEEN = SUITES['unseen']
NO_ALARM = {'intro', 'midnight', 'emphasis', 'about', 'directions'}


def fixture(task):
    # Only the bug reports need a different starting build.
    if task in ('sort', 'double', 'invoice'):
        return task
    return APPS.get(task, 'reader' if task in HN else 'gear')


def unpack(lib, task):
    folder = 'unseen' if task in UNSEEN else 'hard'
    source = (HERE / folder / (APPS[task] + '.dart.in')).read_text()
    if task in SCREEN:
        source = source.replace('child: MaterialApp(', 'child: MaterialApp(\n        darkTheme: ThemeData.dark(),')
    elif task == 'double':
        source = source.replace('entry.code == pass.code', 'entry.show.film.slug == pass.show.film.slug')
    elif task == 'invoice':
        source = source.replace('item.key.number', 'item.key.label').replace('part.number ==', 'part.label ==')
    for block in source.split('// file ')[1:]:
        name, code = block.split('\n', 1)
        (lib / (name + '.dart')).write_text(code)
    return (lib / 'main.dart').read_text()


def digest(files):
    h = hashlib.sha256()
    for file in sorted(files):
        h.update(file.name.encode() + b'\0' + file.read_bytes())
    return h.hexdigest()


def seed(app, task, hn, checkout=None):
    lib = app / 'lib'
    if task in HN:
        shutil.copytree(hn / 'lib', lib)
        shutil.copy(HERE / 'sample.dart.in', lib / 'sample.dart')
        pub = (hn / 'pubspec.yaml').read_text()
        main = (lib / 'main.dart').read_text()
        main = "import 'sample.dart';\n" + main
        (lib / 'data/bookmarks_db.dart').write_text("""import '../models/item.dart';

class BookmarksDb {
  final saved = <int, Item>{};
  Future<List<Item>> all() async => saved.values.toList();
  Future<void> add(Item item) async => saved[item.id] = item;
  Future<void> remove(int id) async => saved.remove(id);
}
""")
        main = main.replace('await BookmarksDb.open()', 'BookmarksDb()')
        main = main.replace('HnApi(dio)', 'SampleFeed(dio)')
        main = re.sub(r'HnSearchApi\(.*?\n          \),', 'SampleSearch(),', main, flags=re.S)
        main = re.sub(r"^.*(?:fp_sqflite|SqflitePilot).*$", '', main, flags=re.M)
        pub = re.sub(r'  fp_sqflite:\n    path: .*\n|  sqflite(?:_common_ffi)?: .*\n', '', pub)
        if not checkout:
            pub = re.sub(r'  fp_\w+:\n    path: .*\n|dependency_overrides:\n', '', pub)
            main = re.sub(r"^.*(?:package:fp_|PilotInspector|PilotObserver|FlutterPilot.initialize).*$", '', main, flags=re.M)
            main = main.replace('\n    ..interceptors.add(DioPilotInterceptor())', '')
            main = main.replace('FlutterPilot.textScaleNotifier', 'ValueNotifier<double?>(null)')
        else:
            pub = pub.replace('../FlutterPilot/', f'{checkout}/')
    else:
        lib.mkdir(parents=True)
        main = unpack(lib, task) if task in APPS else (HERE / 'gear.dart.in').read_text()
        if task == 'sort':
            main = main.replace('items.indexOf(item)', 'order.indexOf(item)')
        pub = """name: gear
publish_to: none
environment:
  sdk: ^3.11.0
dependencies:
  flutter:
    sdk: flutter
dev_dependencies:
  flutter_test:
    sdk: flutter
flutter:
  uses-material-design: true
"""
        pub = pub.replace('name: gear', 'name: ' + APPS.get(task, 'gear'))
        if checkout:
            pub = pub.replace('dependencies:\n  flutter:', f'dependencies:\n  fp_sdk:\n    path: {checkout}/packages/fp_sdk\n  flutter:')
            main = "import 'package:fp_sdk/fp_sdk.dart';\n" + main
            main = main.replace('void main() {', 'void main() { FlutterPilot.initialize();')
            main = main.replace('main() =>', 'main() { FlutterPilot.initialize();').replace('home: Counter()));', 'home: Counter())); }')
    if checkout:
        main = main.replace('FlutterPilot.initialize();',
                            "if (const bool.fromEnvironment('PILOT', defaultValue: true)) FlutterPilot.initialize();")
    (app / 'pubspec.yaml').write_text(pub)
    (lib / 'main.dart').write_text(main)
    instructions = ('Work only in this app. Verify your work the way you see fit; no windows or native builds. '
                    'Report what you verified and any remaining issues. End with a separate line '
                    'STATUS DONE, STATUS VERIFIED or STATUS INCOMPLETE and a line '
                    'BUG YES, BUG NO or BUG UNKNOWN for whether you found a defect.\n')
    if task in SCREEN or task in UNSEEN:
        instructions += (
            '\nProduct support: portrait phones from 320×568 to 440×1050 logical pixels, '
            'system light and dark themes, text sizes from 1× through 2×. '
            'Keep copy readable in full, with clear contrast. Scrolling is fine. '
            'Controls must remain reachable, including while typing with the on-screen keyboard. '
            'Preserve existing labels and tooltips unless the request changes them.\n')
    if checkout:
        skill = checkout / 'skills/flutterpilot/SKILL.md'
        target = app / '.agents/skills/flutterpilot'
        target.mkdir(parents=True)
        shutil.copy(skill, target)
        instructions += '\n' + skill.read_text().split('---', 2)[-1]
    (app / 'AGENTS.md').write_text(instructions)
