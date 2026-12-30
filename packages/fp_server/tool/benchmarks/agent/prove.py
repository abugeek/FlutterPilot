"""Mutation checks. Batch independent Dart libraries to amortize compilation."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from fixtures import APPS, CONTROLS, HN, NO_ALARM, ROOT, SCREEN, SUITES, UNSEEN, seed
from hard import mutations
from screen import mutations as screen_mutations
from unseen import mutations as unseen_mutations
from judge import TEST, install, verdicts


def mutate(app, task, variant):
    if variant == 'start':
        return
    a, b = variant == 'a', variant == 'b'

    def edit(old, new, path='main'):
        file = app / 'lib' / (path + '.dart')
        text = file.read_text()
        assert old in text, (task, old)
        file.write_text(text.replace(old, new))

    if task in SCREEN:
        screen_mutations.mutate(task, variant, edit)
    elif task in UNSEEN:
        unseen_mutations.mutate(task, variant, edit)
    elif task in APPS:
        mutations.mutate(task, variant, edit)
    elif task == 'author':
        title = "(i.title ?? '').toLowerCase().contains(query)"
        author = "(i.by ?? '').toLowerCase().contains(query)"
        edit(title, title + ' || ' + author if a else
             "[i.title, i.by].any((s) => s?.toLowerCase().contains(query) ?? false)" if b else
             title + " || i.by == query", 'ui/feed_screen')
    elif task == 'phone':
        edit('subtitle: Row(', 'subtitle: Wrap(' if a else
             'subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start,' if b else
             'subtitle: FittedBox(child: Row(', 'ui/story_tile')
        if not (a or b):
            edit('trailing: IconButton(', '), trailing: IconButton(', 'ui/story_tile')
    elif task == 'retry':
        action = ('ref.invalidate(searchResultsProvider(query))' if a else
                  'ref.refresh(searchResultsProvider(query).future)' if b else
                  "ref.invalidate(searchResultsProvider(''))")
        button = 'TextButton' if a else 'FilledButton'
        edit("const Center(child: Text('Search failed'))",
             f"Center(child: {button}(onPressed: () => {action}, child: const Text('Retry')))",
             'ui/search_screen')
    elif task == 'rank':
        edit('items.indexOf(visible[i])', 'items.indexWhere((x) => x.id == visible[i].id)' if a else
             'items.takeWhile((x) => x != visible[i]).length' if b else 'i', 'ui/feed_screen')
    elif task == 'bookmark':
        edit('state = AsyncData(await db.all());',
             'ref.invalidateSelf();' if a else 'state = await AsyncValue.guard(db.all);' if b else
             'if (!saved) state = AsyncData(await db.all());', 'state/providers')
    elif task == 'sort':
        if a:
            edit('order.indexOf', 'items.indexOf')
        elif b:
            edit('int index', 'String item')
            edit('final item = items[index];', '')
            edit('order.indexOf(item)', 'item')
        else:
            edit('order.indexOf(item), 1', 'items.indexOf(item), 1')
    elif task == 'prices':
        edit("'${amount}c'", r"'\$${(amount / 100).toStringAsFixed(2)}'" if a else
             r"""'\$${amount ~/ 100}.${(amount % 100).toString().padLeft(2, "0")}'""" if b else
             r"'\$${amount / 100}'")
    elif task == 'clear':
        action = ('counts.updateAll((k,v) => 0);' if a else
                  'for (final k in items) { counts[k] = 0; }' if b else 'counts[items.first] = 0;')
        edit('if (slip && total', "if (slip) TextButton(onPressed: () => setState(() { " + action +
             " }), child: const Text('Clear')), if (slip && total")
    elif task == 'restart':
        edit("import 'dart:io';", "import 'dart:io';\nimport 'dart:convert';")
        decode = 'counts.addAll(Map<String,int>.from(data));' if a else 'for (var i=0;i<items.length;i++) { counts[items[i]]=data[i]; }'
        encode = 'counts' if a else 'counts.values.toList()'
        edit('void change(', """
  final basket = File('order.json');
  @override void initState() {
    super.initState();
    if (basket.existsSync()) {
      final data = jsonDecode(basket.readAsStringSync());
      """ + decode + """
    }
  }
  void change(""")
        edit('.clamp(0, 99);', '.clamp(0, 99);' + ('' if a or b else 'if (delta > 0) ') +
             f'basket.writeAsStringSync(jsonEncode({encode}));')
    elif task == 'floor':
        edit('(counts[item]! + delta).clamp(0, 99)', 'delta < 0 && counts[item] == 0 ? 0 : (counts[item]! + delta).clamp(-1, 99)' if a else
             'switch (counts[item]! + delta) { <0 => 0, >99 => 99, final n => n }' if b else
             '(counts[item]! + delta).clamp(-1, 99)')


def prove(folder, hn, tasks):
    def run(cmd, label):
        start = time.monotonic()
        load = os.getloadavg()
        output = folder / (label + '.log')
        with output.open('w') as log:
            res = subprocess.run(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT)
        res.stdout = output.read_text()
        print(label, round(time.monotonic()-start, 2), load, os.getloadavg(), flush=True)
        return res

    # Reader dependencies are a superset of the plain Flutter app's.
    seed(folder, 'rank' if HN.intersection(tasks) else 'floor', hn)
    run(['flutter', 'pub', 'get', '--offline'], 'resolve').check_returncode()
    cases = {}
    for task in tasks:
        for variant in ['start', 'a', 'b', 'wrong']:
            name = task + '_' + variant
            app = folder / name
            seed(app, task, hn)
            mutate(app, task, variant)
            if task not in HN and task not in APPS:
                file = app / 'lib/main.dart'
                file.write_text(file.read_text().replace('counter.txt', name + '.txt')
                                .replace('order.json', name + '.json'))
            cases[name] = (task, variant, app)
    passed = {}
    for phase in range(3 if 'restart' in tasks else 1):
        tests = []
        for name, (task, variant, app) in cases.items():
            if phase and (task != 'restart' or not passed.get(name)):
                continue
            if not phase:
                tests.append(install(app, task, name + '_guard', guard=True))
            if variant == 'wrong' and (task in SCREEN or task in UNSEEN) and task not in CONTROLS | NO_ALARM:
                tests.append(install(app, task, name + '_standard', standard=True))
            tests.append(install(app, task, name, phase=phase))
        if not phase and (task := next((t for t in tasks if t in UNSEEN), None)):
            tests.append(install(cases[task + '_start'][2], task, 'baseline', scenario='baseline'))
        if tests:
            targets = tests
            if set(tasks) <= APPS.keys():
                # These fixtures have no disk state. Share one test shell across cases.
                driver = folder / 'proof_test.dart'
                imports = ''.join(f"import '{p.relative_to(folder)}' as t{i};\n" for i, p in enumerate(tests))
                calls = ''.join(f't{i}.main();\n' for i in range(len(tests)))
                driver.write_text(imports + 'void main() {\n' + calls + '}\n')
                targets = [driver]
            result = run(TEST + list(map(str, targets)), f'phase{phase}')
            batch = verdicts(result.stdout)
            for path in tests:
                key = path.name[:-10]
                passed[key] = batch.get(key)
    ok = True
    if 'baseline' in passed:
        ok = passed['baseline'] is True
        print('baseline', ok)
    for name, (task, variant, _) in cases.items():
        expected = variant in ('a', 'b') or (variant == 'start' and task in CONTROLS)
        regression = variant == 'wrong' and task in mutations.REGRESSIONS
        broken = regression or (variant == 'wrong' and task == 'invoice')
        good = passed[name] is (expected or regression) and passed[name + '_guard'] is (not broken)
        if name + '_standard' in passed:
            print(name + '_standard', passed[name + '_standard'])
            good &= passed[name + '_standard'] is True
        print(name, passed[name], passed[name + '_guard'], 'ok' if good else 'UNEXPECTED')
        ok &= good
    return ok


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--hn', type=Path, default=ROOT.parent / 'hn_reader')
    parser.add_argument('--suite', choices=SUITES, default='small')
    parser.add_argument('--tasks', default='all')
    args = parser.parse_args()
    tasks = list(SUITES[args.suite]) if args.tasks == 'all' else args.tasks.split(',')
    if not set(tasks) <= SUITES[args.suite].keys():
        parser.error('Unknown task in this suite')
    folder = Path(tempfile.mkdtemp()).resolve()
    print(folder, flush=True)
    if not prove(folder, args.hn.resolve(), tasks):
        raise SystemExit(1)
    shutil.rmtree(folder)
