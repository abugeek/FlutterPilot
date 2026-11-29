/// Type names, built once per type.
///
/// `runtimeType.toString()` builds a new string on every call (and walks the
/// type arguments of a generic such as `ValueListenableBuilder<int>`). The
/// inspector asks for the name of every element on screen after every action,
/// on the app's UI isolate, so on a busy screen that cost showed up as dropped
/// frames in the app being measured. A screen has a few hundred distinct
/// types, so the cache stays small.
library;

final Map<Type, String> _names = <Type, String>{};
final Map<Type, String> _baseNames = <Type, String>{};

/// `o.runtimeType.toString()`, cached per type.
String typeNameOf(Object o) {
  final type = o.runtimeType;
  return _names[type] ??= type.toString();
}

/// [typeNameOf] without type arguments: `ValueListenableBuilder<int>` is
/// `ValueListenableBuilder`.
String baseTypeNameOf(Object o) {
  final type = o.runtimeType;
  return _baseNames[type] ??= typeNameOf(o).split('<').first;
}
