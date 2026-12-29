/// Canonicalizes MCP tool arguments: schemas list one name per argument
/// (`key` for the widget), and the other names agents send for it
/// (`target`, `selector`, `identifier`, `dbName`/`database`) keep working.
Map<String, dynamic> normalizeToolParams(Map<String, dynamic> parameters) {
  final p = Map<String, dynamic>.from(parameters);

  String? firstNonEmpty(List<String> keys) {
    for (final key in keys) {
      final value = p[key];
      if (value == null) continue;
      final text = value.toString();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  void alias(List<String> names) {
    final value = firstNonEmpty(names);
    if (value == null) return;
    for (final name in names) {
      p[name] ??= value;
    }
  }

  _normalized.forEach(alias);
  return p;
}

/// [args] with names an agent guessed brought to the ones the schema
/// [properties] have, where only one can be meant: `timeout_ms` or
/// `Timeoutms` for `timeoutMs`, and `text` for `key` in a tool that finds a
/// widget and takes no text of its own (wait_for, scroll_into_view). The
/// call logs show both; each refusal cost the agent a turn.
Map<String, dynamic> withGuessedNames(
  Map<String, dynamic> args,
  Iterable<String> properties,
) {
  final known = knownToolArguments(properties);
  if (args.keys.every(known.contains)) return args;
  String plain(String name) => name.replaceAll('_', '').toLowerCase();
  String meant(String given) {
    if (known.contains(given)) return given;
    if (given == 'text' && properties.contains('key')) return 'key';
    final same = [
      for (final name in properties)
        if (plain(name) == plain(given)) name,
    ];
    return same.length == 1 ? same.single : given;
  }

  final named = <String, dynamic>{};
  for (final MapEntry(key: given, :value) in args.entries) {
    final name = meant(given);
    // Sent under both names: which one counts is not ours to pick.
    named[args.containsKey(name) || named.containsKey(name) ? given : name] =
        value;
  }
  return named;
}

/// Names that mean the same argument in every tool.
const _normalized = [
  ['target', 'key', 'identifier', 'selector'],
  ['rootTarget', 'rootKey', 'rootSelector', 'root'],
  ['expected', 'expect', 'expectedValue'],
  ['dbName', 'database'],
];

/// Parameters that were snake_case among camelCase ones: the schema lists
/// the new name, the tool and the SDK in the app still read the former one,
/// and a caller may send either.
const _renamed = {
  'clearFirst': 'clear_first',
  'sinceSeconds': 'since_seconds',
  'statusFilter': 'status_filter',
};

/// [args] with each renamed parameter also under its former name, its type
/// kept ([normalizeToolParams] makes strings of what it copies).
Map<String, dynamic> withFormerNames(Map<String, dynamic> args) {
  if (!_renamed.keys.any(args.containsKey)) return args;
  return {
    ...args,
    for (final MapEntry(key: name, value: former) in _renamed.entries)
      if (args.containsKey(name) && !args.containsKey(former))
        former: args[name],
  };
}

/// Old names single tools still read.
const _legacy = [
  ['name', 'provider', 'cubit'],
  ['submitWith', 'submitTarget'],
  ['query', 'search', 'filter'],
  ['keyboardInset', 'height'],
  ['urlPattern', 'filter'],
  ['waitForSettled', 'quickSettle'],
];

final _allGroups = <List<String>>[
  ..._normalized,
  ..._legacy,
  for (final e in _renamed.entries) [e.key, e.value],
];

/// Precomputes the full set of accepted argument names (schema properties plus
/// their aliases) once per registered tool.
Set<String> knownToolArguments(Iterable<String> properties) {
  final known = properties.toSet();
  for (final group in _allGroups) {
    if (group.any(known.contains)) known.addAll(group);
  }
  return known;
}

/// The arguments in [given] a tool with these schema [properties] doesn't
/// take. A name counts as known when the schema has it or one of its
/// aliases (`target` for `key`).
List<String> unknownToolArguments(
  Iterable<String> given,
  Iterable<String> properties,
) {
  final known = knownToolArguments(properties);
  return [
    for (final name in given)
      if (!known.contains(name)) name,
  ];
}
