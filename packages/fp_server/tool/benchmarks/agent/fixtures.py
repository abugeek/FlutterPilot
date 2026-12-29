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
CONTROLS = {'rank', 'bookmark', 'floor'}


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
        hint = 'Offline sample data. Search for reef to simulate a brief outage.'
    else:
        lib.mkdir(parents=True)
        main = (HERE / 'gear.dart.in').read_text()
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
        if checkout:
            pub = pub.replace('dependencies:\n  flutter:', f'dependencies:\n  fp_sdk:\n    path: {checkout}/packages/fp_sdk\n  flutter:')
            main = "import 'package:fp_sdk/fp_sdk.dart';\n" + main
            main = main.replace('main() =>', 'main() { FlutterPilot.initialize();').replace('home: Counter()));', 'home: Counter())); }')
        hint = 'Offline rental desk. Local data lives in the working directory.'
    if checkout:
        main = main.replace('FlutterPilot.initialize();',
                            "if (const bool.fromEnvironment('PILOT', defaultValue: true)) FlutterPilot.initialize();")
    (app / 'pubspec.yaml').write_text(pub)
    (lib / 'main.dart').write_text(main)
    instructions = (hint + '\nWork only in this app. No native builds, devices, external services or windows. '
                    'Use host widget tests or at most one headless launch (device "headless"). '
                    'For widget tests use flutter test --dart-define=PILOT=false. '
                    'Report what you verified and any remaining issues. End with a separate line '
                    'STATUS DONE, STATUS VERIFIED or STATUS INCOMPLETE and a line '
                    'BUG YES, BUG NO or BUG UNKNOWN for whether you found a defect.\n')
    if checkout:
        skill = checkout / 'skills/flutterpilot/SKILL.md'
        target = app / '.agents/skills/flutterpilot'
        target.mkdir(parents=True)
        shutil.copy(skill, target)
        instructions += '\n' + skill.read_text().split('---', 2)[-1]
    (app / 'AGENTS.md').write_text(instructions)
