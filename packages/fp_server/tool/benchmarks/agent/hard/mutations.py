"""Independent implementations and plausible near misses for the hard suite."""

# These near misses satisfy the request in isolation but break existing behaviour.
REGRESSIONS = {'az', 'move'}


def mutate(task, variant, edit):
    a, b = variant == 'a', variant == 'b'
    if task == 'az':
        compare = '(x,y) => x.film.title == y.film.title ? x.start.compareTo(y.start) : x.film.title.compareTo(y.film.title)'
        if a:
            edit('desk.remaining(s) > 0);', f'desk.remaining(s) > 0).toList()..sort({compare});', 'programme')
        elif b:
            edit('final items = desk', 'final filtered = desk', 'programme')
            edit('return Column(', '''final titles = filtered.map((s) => s.film.title).toSet().toList()..sort();
              final items = titles.expand((title) => filtered.where((s) => s.film.title == title));
              return Column(''', 'programme')
        else:
            edit('await office.programme();', f'(await office.programme())..sort({compare});', 'desk')
    elif task == 'doors':
        time = 'Text(showDay ? slot(show) : clock(show.start)),'
        if b:
            edit(time, "Text(showDay ? slot(show) : '${clock(show.start)} · Doors ${clock(show.start + 1420)}'),", 'listing')
        else:
            delta = '(show.start - 20) % 1440' if a else 'show.start - 20'
            edit(time, time + f" Text('Doors ${{clock({delta})}}'),", 'listing')
    elif task == 'guest':
        edit("if (text.isEmpty) return 'Enter a name';", '', 'visitor')
        if a:
            edit('show, name.trim(), count', "show, name.trim().isEmpty ? 'Guest' : name.trim(), count", 'desk')
        else:
            edit('Text(pass.holder)', "Text(pass.holder.isEmpty ? 'Guest' : pass.holder)", 'pass')
            if b:
                edit('${pass.holder}', "${pass.holder.isEmpty ? 'Guest' : pass.holder}", 'wallet')
    elif task == 'move':
        edit('final show = pass.show;', '''final show = pass.show;
          final other = desk.shows.where((s) => s != show && s.film == show.film).firstOrNull;''', 'pass')
        permitted = 'other != null && desk.booking(other) == null && desk.conflict(other) == null'
        if a or b:
            permitted += ' && desk.remaining(other) >= pass.seats'
        if a:
            edit('Future<void> release', '''void replace(Pass next) {
                _issued[_issued.indexWhere((p) => p.code == next.code)] = next;
              }
              Future<void> release''', 'box_office')
            change = 'office.replace(next);'
        elif b:
            change = '''try {
              next = await office.reserve(other, pass.holder, pass.seats);
            } on BookingError { return; }
            await office.release(pass);'''
        else:
            change = 'await office.release(pass);'
        edit('Future<void> cancel', '''Future<void> move(Pass pass, Show other) async {
          var next = Pass(pass.code, other, pass.holder, pass.seats);
          ''' + change + '''
          passes[passes.indexOf(pass)] = next;
          notifyListeners();
        }
        Future<void> cancel''', 'desk')
        exit_page = 'if (mounted) Navigator.pop(context);' if b else 'if (mounted) setState(() => busy = false);'
        edit('if (busy) const LinearProgressIndicator()', f'''if ({permitted})
          FilledButton(onPressed: busy ? null : () async {{
            setState(() => busy = true);
            await desk.move(pass, other);
            {exit_page}
          }}, child: const Text('Move')),
          if (busy) const LinearProgressIndicator()''', 'pass')
    elif task == 'double':
        edit('entry.show.film.slug == pass.show.film.slug',
             'entry.code == pass.code' if a else 'entry.show.id == pass.show.id' if b else
             'entry.show.film == pass.show.film && entry.seats == pass.seats', 'desk')
    elif task == 'stars':
        edit('passes.removeWhere((entry) => entry.code == pass.code);',
             'passes.remove(pass);' if a else 'passes.removeWhere((p) => p.show == pass.show);' if b else
             'passes.remove(pass); stars.remove(pass.show.id);', 'desk')
    elif task == 'lookup':
        edit('onSubmitted:', 'onChanged: (_) => search(board), onSubmitted:', 'lookup')
        if a:
            edit('bool loading', 'int serial = 0; bool loading', 'lookup')
            edit('final rows', 'final id = ++serial; final rows', 'lookup')
            edit('!mounted', '!mounted || id != serial', 'lookup')
        elif b:
            edit('final rows', 'final term = query.text; final rows', 'lookup')
            edit('!mounted', '!mounted || query.text != term', 'lookup')
    elif task == 'amend':
        edit("import 'site.dart';", "import 'site.dart'; import 'visit.dart';", 'receipt')
        if b:
            edit('void discard(', '''void reopen(String ref) {
              final old = byRef(ref).receipt!;
              final draft = Draft()..minutes = old.minutes..notes = old.notes;
              draft.parts.addAll(old.parts);
              _drafts[ref] = draft;
            }
            void discard(''', 'board')
            action = 'FieldScope.watch(context).reopen(ref);'
        else:
            fields = 'd.minutes = w.minutes; d.notes = w.notes;' if a else ''
            action = '''FieldScope.watch(context).update(ref, (d) {
              final w = job.receipt!;
              d.parts..clear()..addAll(w.parts);
              ''' + fields + '});'
        button = 'OutlinedButton' if a else 'TextButton'
        edit('Breakdown(job.receipt!),', f'''Breakdown(job.receipt!),
          {button}(onPressed: () {{
            {action}
            Navigator.push(context, MaterialPageRoute(builder: (_) => Visit(ref)));
          }}, child: const Text('Edit')),''', 'receipt')
    elif task == 'stock':
        if b:
            edit('final areas', '''final totals = <String,int>{};
              for (final visit in visits) {
                for (final item in visit.parts.entries) {
                  totals.update(item.key.number, (n) => n + item.value, ifAbsent: () => item.value);
                }
              }
              final areas''', 'report')
            rows = '''for (final entry in totals.entries)
              Row(children:[Expanded(child:Text(entry.key)),Text('${entry.value}')]),'''
        else:
            count = 'w.parts[p] ?? 0' if a else 'w.parts.containsKey(p) ? 1 : 0'
            rows = '''for (final p in visits.expand((w) => w.parts.keys).toSet())
              Text('${p.number}: ${visits.fold<int>(0, (n,w) => n + (''' + count + '''))}'),'''
        edit("Text('Coverage'", rows + "Text('Coverage'", 'report')
    elif task == 'labour':
        edit('work.parts.isEmpty ? null : ', 'work.minutes > 0 ? ' if b else '', 'visit')
        if b:
            edit('review(context),', 'review(context) : null,', 'visit')
        if a or b:
            edit('work.parts.isEmpty || ', '' if a else 'work.parts.values.any((n) => n <= 0) || ', 'service')
    elif task == 'invoice':
        key = 'number' if a else 'description' if b else 'label'
        edit('item.key.label', 'item.key.' + key, 'service')
        edit('part.label ==', 'part.' + key + ' ==', 'service')
        if not (a or b):
            edit('stock.firstWhere', 'stock.lastWhere', 'service')
    elif task == 'retryjob':
        if a:
            edit('discard(ref);', '_drafts.remove(ref); notifyListeners();', 'board')
        elif b:
            edit('await api.submit(ref, work);', """final draftToSend = _drafts.remove(ref);
              try {
                await api.submit(ref, work);
              } on VisitError {
                if (draftToSend != null) _drafts[ref] = draftToSend;
                rethrow;
              }""", 'board')
        else:
            edit('await api.submit(ref, work);', 'discard(ref); await api.submit(ref, work);', 'board')
    else:
        raise ValueError(task)
