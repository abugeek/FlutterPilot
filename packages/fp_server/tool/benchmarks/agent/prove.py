"""Mutation checks. Batch independent Dart libraries to amortize compilation."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from fixtures import CONTROLS, HN, ROOT, TASKS, seed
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

    if task == 'author':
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
        res = subprocess.run(cmd, cwd=folder, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        print(label, round(time.monotonic()-start, 2), load, os.getloadavg(), flush=True)
        (folder / (label + '.log')).write_text(res.stdout)
        return res

    # Reader dependencies are a superset of the plain Flutter app's.
    seed(folder, 'rank', hn)
    run(['flutter', 'pub', 'get', '--offline'], 'resolve').check_returncode()
    cases = {}
    for task in tasks:
        for variant in ['start', 'a', 'b', 'wrong']:
            name = task + '_' + variant
            app = folder / name
            seed(app, task, hn)
            mutate(app, task, variant)
            if task not in HN:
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
            tests.append(install(app, task, name, phase=phase))
        if tests:
            result = run(TEST + list(map(str, tests)), f'phase{phase}')
            batch = verdicts(result.stdout)
            for path in tests:
                key = path.name[:-10]
                passed[key] = batch.get(key)
    ok = True
    for name, (task, variant, _) in cases.items():
        expected = variant in ('a', 'b') or (variant == 'start' and task in CONTROLS)
        good = passed[name] is expected and passed[name + '_guard'] is True
        print(name, passed[name], passed[name + '_guard'], 'ok' if good else 'UNEXPECTED')
        ok &= good
    return ok


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--hn', type=Path, default=ROOT.parent / 'hn_reader')
    parser.add_argument('--tasks', default=','.join(TASKS))
    args = parser.parse_args()
    folder = Path(tempfile.mkdtemp()).resolve()
    print(folder, flush=True)
    if not prove(folder, args.hn.resolve(), args.tasks.split(',')):
        raise SystemExit(1)
    shutil.rmtree(folder)
