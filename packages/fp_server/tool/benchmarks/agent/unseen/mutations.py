"""Independent positive edits and a plausible mistake for each request."""


def mutate(task, variant, edit):
    a, b = variant == 'a', variant == 'b'
    if task == 'optics':
        edit("String note = '';", "String note = '', optics = '';", 'target')
        edit('var draft = note;', 'var draft = note, glass = optics;', 'target')
        edit('() => note = draft', '() {note = draft; optics = glass;}', 'target')
        edit('if (note.isNotEmpty)', 'if (optics.isNotEmpty) Text(optics), if (note.isNotEmpty)', 'target')
        if a:
            edit('AlertDialog(', 'AlertDialog(scrollable: true,', 'target')
        wrap = 'SingleChildScrollView(child:' if b else ''
        edit('content: TextFormField(', f'content: {wrap}Column(mainAxisSize: MainAxisSize.min, children: [TextFormField(', 'target')
        edit('actions: [', """TextFormField(initialValue: optics, onChanged: (v) => glass = v,
            decoration: const InputDecoration(labelText: 'Optics'))])""" + ('),' if b else ',') + ' actions: [', 'target')
    elif task == 'packall':
        total = "Text('Packed ${packed.length} of ${gear.length}')"
        layout = 'Wrap(' if a else 'Column(mainAxisSize: MainAxisSize.min,' if b else 'Row('
        edit(total, layout + f"""children: [{total}, FilledButton(
          onPressed: () => setState(() => packed.addAll(gear)), child: const Text('Pack all'))])""", 'kit')
    elif task == 'nebula':
        color = ('Theme.of(context).brightness == Brightness.dark ? Colors.blue.shade100 : Colors.blue.shade900'
                 if a else 'Theme.of(context).colorScheme.primary' if b else 'Colors.blue.shade900')
        name = 'Expanded(child: Text(target.name)),'
        edit(name, name + f"if (target.kind == 'Nebula') Text(target.kind, style: TextStyle(color: {color})),")
    elif task == 'peaks':
        info = ("Text('${target.constellation} · ${target.peak}')" if a else
                ('Wrap(spacing: 8,' if b else 'Row(') + "children: [Text(target.constellation), Text(' · Peak ${target.peak}')])")
        edit('Expanded(child: Text(target.name)),',
             f'Expanded(child: Column(children: [Text(target.name), {info}])),')
    elif task == 'hint':
        edit('Text(target.peak),', 'Text(target.peak), Text(target.tip),', 'target')
        if a or b:
            edit('SizedBox(\n              height: 116,', 'Padding(padding: const EdgeInsets.all(8),' if a else
                 'ConstrainedBox(constraints: const BoxConstraints(minHeight: 116),', 'target')
    elif task == 'intro':
        edit("const Text('Tonight’s targets')", "const Text('Choose a target')" if a else
             "const Text.rich(TextSpan(text: 'Choose a target'))" if b else "const Text('Choose target')")
    elif task == 'midnight':
        edit('(endHour - startHour)', '((endHour - startHour) % 24)' if a else
             '(endHour + (endHour < startHour ? 24 : 0) - startHour)' if b else
             '(endHour - startHour).abs()', 'almanac')
    elif task == 'emphasis':
        label = "Text('Check batteries')"
        if b:
            edit('const Padding(', 'Padding(', 'kit')
            edit(label, f'DefaultTextStyle.merge(style: const TextStyle(fontWeight: FontWeight.w800), child: const {label})', 'kit')
        else:
            weight = 'bold' if a else 'w500'
            edit(label, f"Text('Check batteries', style: TextStyle(fontWeight: FontWeight.{weight}))", 'kit')
    elif task == 'about':
        page = """Scaffold(appBar: AppBar(title: const Text('About')),
            body: const Center(child: Text('Built for clear nights.')))"""
        if a:
            edit('routes: {', "routes: {'/about': (_) => " + page + ',')
            edit("'Sites', 'History'", "'Sites', 'History', 'About'")
        else:
            action = 'push' if b else 'pushReplacement'
            edit('for (final page', f"""TextButton(onPressed: () => Navigator.{action}(context,
                MaterialPageRoute(builder: (_) => {page})), child: const Text('About')),
                for (final page""")
    elif task == 'directions':
        button = 'FilledButton' if a else 'TextButton'
        label = "Text('Take the north trail.')"
        extra = (f'if (open) {label}' if a else f'Visibility(visible: open, child: {label})' if b else
                 f"if (open) Row(children: [{label}, Text('1.5 km')])")
        edit('class Sites extends StatelessWidget {\n  const Sites({super.key});', """class Sites extends StatefulWidget {
          const Sites({super.key});
          @override State<Sites> createState() => _SitesState();
        }
        class _SitesState extends State<Sites> {
          bool open = false;""", 'places')
        edit('children: const [', 'children: [', 'places')
        edit("Text('Ridge'),", f"""Text('Ridge'),
            {button}(onPressed: () => setState(() => open = !open),
                child: Text(open ? 'Hide directions' : 'Show directions')),
            {extra},""", 'places')
