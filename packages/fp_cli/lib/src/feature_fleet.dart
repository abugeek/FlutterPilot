part of 'feature_workflow.dart';

/// Each writer owns a different app and MCP connection. All writers read
/// the same project files, so a round must finish everywhere before any
/// source write (including rollback). A session label comes from the CLI.
class FeatureFleet {
  FeatureFleet(
    String primary,
    FeatureRequest request,
    Map<String, FeatureRequest> also,
  ) : _sessions = {primary: request, ...also} {
    if (also.isEmpty ||
        _sessions.length != also.length + 1 ||
        _sessions.keys.any((name) => !FeaturePlan.validId.hasMatch(name)) ||
        _sessions.keys.map((name) => name.toLowerCase()).toSet().length !=
            _sessions.length) {
      throw const FormatException(
        'Use distinct session names for --name and each --also.',
      );
    }
  }

  final Map<String, FeatureRequest> _sessions;
  final _pins = <String, ({String instance, String device})>{};
  final _learned = <String, LearnedDesign>{};
  final _uncertain = <String>{};

  // Catch per-session failures so the caller gets evidence from the other
  // sessions and cannot start restoring files while another probe is busy.
  Future<Map<String, FeatureJson>> _all(
    Future<FeatureJson> Function(String, FeatureRequest) action,
  ) async {
    final entries = await Future.wait([
      for (final entry in _sessions.entries)
        () async {
          try {
            return MapEntry(entry.key, await action(entry.key, entry.value));
          } on Object {
            return MapEntry(entry.key, <String, dynamic>{
              'incomplete': true,
              'passed': false,
              'reason': 'Session unavailable. Check its writer and connection.',
            });
          }
        }(),
    ]);
    return Map.fromEntries(entries);
  }

  Future<FeatureJson> _probe(
    String name,
    FeatureRequest send,
    FeaturePlan plan, {
    required bool prepare,
    required bool reload,
    required bool learn,
    bool inspectScreen = false,
  }) async {
    final pin = _pins[name];
    final reply = await send({
      'action': 'feature',
      'plan': plan.data,
      'prepare': prepare,
      'reload': reload,
      if (learn) 'learn': true,
      if (inspectScreen) 'inspectScreen': true,
      if (inspectScreen && prepare && reload) 'inspectOpening': true,
      if (!prepare) ...{
        'expectedInstance': pin!.instance,
        'expectedDevice': pin.device,
      },
    });
    final result = reply['result'];
    if (reply['ok'] != true || result is! FeatureJson) {
      throw StateError('Worker unavailable.');
    }
    if (!prepare &&
        (result['instance'] != pin!.instance ||
            result['device'] != pin.device)) {
      return {
        'incomplete': true,
        'passed': false,
        'reason': 'The app or writer changed during verification.',
      };
    }
    return {...result};
  }

  Future<FeatureJson> prepare(
    FeaturePlan plan, {
    bool apply = false,
    bool inspectScreen = false,
    String learning = 'off',
    ProjectDesign? memory,
  }) async {
    if (!plan.canRepeat || plan.checkpoints.length != plan.phases.length) {
      throw const FormatException(
        'Use --also with assertion-only cases and checkpoint every case. No setup, actions or restart.',
      );
    }
    final rows = await _all(
      (name, send) => _probe(
        name,
        send,
        plan,
        prepare: true,
        reload: apply,
        learn: learning != 'off',
        inspectScreen: inspectScreen,
      ),
    );
    final seen = <String, String>{};
    final targets = <String, FeatureJson>{};
    for (final MapEntry(:key, :value) in rows.entries) {
      final instance = value['instance'], device = value['device'];
      final item = targets[key] = <String, dynamic>{
        'app': ?value['app'],
        'references': ?value['references'],
        'screenReview': ?value['screenReview'],
        'missingReferences': ?value['missingReferences'],
      };
      if (value['ready'] != true ||
          instance is! String ||
          instance.isEmpty ||
          device is! String ||
          device.isEmpty) {
        item['reason'] =
            value['reason'] ?? 'Missing app identity or writer lease.';
      } else if (seen.containsKey(instance)) {
        item['reason'] =
            'Same app instance as ${seen[instance]}. Select a distinct writer.';
      } else {
        seen[instance] = key;
        _pins[key] = (instance: instance, device: device);
        item['device'] = device;
        if (learning != 'off') {
          final design = LearnedDesign(
            value['samples'],
            enforce: learning == 'enforce',
            viewCount: (plan.visual['viewports'] as List?)?.length ?? 1,
            spec: plan.visual['designSpec'],
          );
          _learned[key] = design;
          memory?.deferTo(value['samples']);
          item['designBaseline'] = design.summary;
          if (design.enforce && design.unavailable != null) {
            item['reason'] = design.unavailable;
          }
        }
      }
      item['ready'] = item['reason'] == null;
    }
    final failed = targets.entries
        .where((e) => e.value['ready'] != true)
        .firstOrNull;
    return {
      'ready': failed == null,
      'targets': targets,
      if (failed != null) 'reason': '${failed.key}: ${failed.value["reason"]}',
    };
  }

  Future<FeatureJson> verify(
    FeaturePlan plan, {
    required bool reload,
    void Function(String, FeatureJson)? observe,
  }) async {
    final targets = await _all((name, send) async {
      final result = await _probe(
        name,
        send,
        plan,
        prepare: false,
        reload: reload,
        learn: observe != null || _learned.containsKey(name),
      );
      if (result['incomplete'] != false) {
        return {...result, 'incomplete': true, 'passed': false};
      }
      observe?.call(name, result);
      _learned[name]?.compare(result);
      // A failed assertion can stop the fixture before the last checkpoint.
      // A visual failure still needs full proof to compare it to a repair.
      final cases = result['cases'];
      final passed = result['passed'];
      final complete =
          cases is Map &&
          (cases['passed'] == false && passed == false ||
              cases['completed'] == plan.phases.length &&
                  _RepairSample.read(plan, result) != null &&
                  result['visual']['passed'] is bool &&
                  (passed == false || result['visual']['passed'] == true));
      if (passed is! bool || !complete) {
        return {
          ...result,
          'incomplete': true,
          'passed': false,
          'reason':
              'Missing checkpoint evidence. Check the session worker version.',
        };
      }
      return result;
    });
    for (final MapEntry(:key, :value) in targets.entries) {
      if (value['incomplete'] != false) _uncertain.add(key);
    }
    final gap = _uncertain.firstOrNull;
    return {
      'targets': targets,
      'passed': targets.values.every((v) => v['passed'] == true),
      'incomplete': gap != null,
      if (gap != null) 'reason': '$gap: ${targets[gap]!["reason"]}',
    };
  }

  Future<FeatureJson> reloadOriginal() async {
    final rows = await _all((name, send) async {
      if (_uncertain.contains(name)) return {'ok': false, 'skipped': true};
      final pin = _pins[name]!;
      final result = await send({
        'action': 'call',
        'expectedInstance': pin.instance,
        'expectedDevice': pin.device,
        'tool': 'hot_reload',
        'arguments': <String, dynamic>{},
      });
      return {'ok': result['ok'] == true};
    });
    return {
      'reloaded': rows.values.every((e) => e['ok'] == true),
      'targets': rows,
    };
  }
}
