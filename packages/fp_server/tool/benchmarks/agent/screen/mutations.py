"""Handwritten alternatives. Wrong feature edits also run on a roomy light screen."""


def mutate(task, variant, edit):
    a, b = variant == 'a', variant == 'b'
    if task == 'credits':
        title = 'Text(show.venue.name),'
        credit = "Text('${show.film.director} · ${show.film.language}')," if a else (
            ('Wrap(spacing: 8,' if b else 'Row(') +
            "children: [Text('Director: ${show.film.director}'), const SizedBox(width: 8), Text(show.film.language)]),")
        edit(title, title + credit, 'listing')
    elif task == 'rename':
        tip = "const Text('Use the name on your photo ID.')"
        if a:
            edit('return AlertDialog(', 'return AlertDialog(scrollable: true,', 'visitor')
        field = 'Form(key: form, child: VisitorField(name))'
        body = f'Column(mainAxisSize: MainAxisSize.min, children: [{tip}, {field}])'
        if b:
            body = f'SingleChildScrollView(child: {body})'
        edit(field, body, 'visitor')
    elif task == 'pin':
        button = """FilledButton(
              onPressed: saving ? null : () => submit(desk),
              child: const Text('Confirm'),
            )"""
        edit(button + ',', '', 'booking')
        if a:
            edit('body: Form(', 'body: SafeArea(child: Column(children: [Expanded(child: Form(', 'booking')
            edit('      ),\n    );', f'      )), {button}])),\n    );', 'booking')
        else:
            inset = 'MediaQuery.viewInsetsOf(context).bottom' if b else '0'
            edit('body: Form(', f'''bottomNavigationBar: Padding(
                padding: EdgeInsets.only(bottom: {inset}), child: SafeArea(child: {button})),
                body: Form(''', 'booking')
    elif task == 'venuecheck':
        if a:
            edit('final film = show.film;', 'final film = show.film; final venue = show.venue;', 'film')
            edit('show.venue.', 'venue.', 'film')
            edit('arguments: show.venue', 'arguments: venue', 'film')
        else:
            venue = 'desk.shows.singleWhere((s) => s.id == show.id).venue' if b else 'desk.shows.first.venue'
            edit('arguments: show.venue', 'arguments: ' + venue, 'film')
    elif task == 'urgent':
        label = ("Text('Urgent', style: TextStyle(color: Theme.of(context).colorScheme.error))" if a else
                 "const Chip(label: Text('Urgent'))" if b else
                 "const Text('Urgent', style: TextStyle(color: Color(0xff8b0000)))")
        edit('Text(job.fault),', f'Text(job.fault), if (job.urgent) {label},', 'job_tile')
    elif task == 'reset':
        total = "Text('Materials ${money(draft.snapshot().materials)}')"
        layout = 'Wrap(spacing: 8,' if a else 'Column(mainAxisSize: MainAxisSize.min,' if b else 'Row('
        edit(total, layout + f'''children: [{total}, TextButton(
            onPressed: () => board.update(widget.ref, (d) => d.parts.clear()),
            child: const Text('Clear parts'))])''', 'parts')
    elif task == 'dock':
        button = """TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          )"""
        edit(button + ',', '', 'parts')
        total = "Text('Materials ${money(draft.snapshot().materials)}')"
        if a or b:
            layout = 'Column(mainAxisSize: MainAxisSize.min,' if a else 'Wrap(spacing: 12,'
            edit(total, layout + f'children: [{total}, {button}])', 'parts')
        else:
            edit('body: ListView(', 'body: Stack(children: [ListView(', 'parts')
            edit('bottomNavigationBar:', f'''Positioned(bottom: 0, left: 0, right: 0,
                child: Material(child: SizedBox(height: 64, child: {button}))) ]),
                bottomNavigationBar:''', 'parts')
    elif task == 'partscheck':
        edit('count == 0) {', 'count <= 0) {' if a else 'count < 1) {' if b else 'delta < 0) {', 'models')
