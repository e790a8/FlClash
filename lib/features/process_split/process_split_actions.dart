import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/clash_config.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'process_split_store.dart';

/// Single place that synchronizes the managed process rules with the rule
/// table and persists the owning ids. Both the sheet and the outbound segment
/// switch go through here so mode changes cannot leave orphaned rules.
class ProcessSplitActions {
  const ProcessSplitActions._();

  /// Replaces the managed block for [data].
  ///
  /// Disabled or empty selections delete the previously managed rows while
  /// keeping the chosen apps/exit so the setup can be re-enabled later.
  static Future<ProcessSplitData> publish(
    WidgetRef ref,
    int profileId,
    ProcessSplitData data,
  ) async {
    final rulesNotifier = ref.read(profileRulesProvider(profileId).notifier);
    final currentIds =
        ref.read(profileRulesProvider(profileId)).value?.map((rule) {
          return rule.id;
        }).toSet() ??
        const <int>{};

    final staleIds = data.managedIds.where(currentIds.contains);
    if (staleIds.isNotEmpty) {
      rulesNotifier.delAll(staleIds);
    }

    final ProcessSplitData saved;
    if (data.enabled && data.apps.isNotEmpty && data.exit.isNotEmpty) {
      final apps = [...data.apps]
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      final rules = <Rule>[
        for (final exe in apps) Rule.parse('PROCESS-NAME,$exe,${data.exit}'),
        if (data.mode == ProcessSplitMode.whitelist) Rule.parse('MATCH,DIRECT'),
      ];
      rulesNotifier.putAll(rules);
      saved = ProcessSplitData(
        enabled: true,
        mode: data.mode,
        exit: data.exit,
        apps: apps,
        ruleIds: [for (final rule in rules) rule.id],
        matchId: data.mode == ProcessSplitMode.whitelist ? rules.last.id : null,
      );
    } else {
      saved = ProcessSplitData(
        enabled: false,
        mode: data.mode,
        exit: data.exit,
        apps: data.apps,
      );
    }

    await ProcessSplitStore.save(profileId, saved);
    ref.invalidate(processSplitEnabledProvider(profileId));
    ref
        .read(setupActionProvider.notifier)
        .applyProfileDebounce(force: true, silence: true);
    return saved;
  }

  /// Leaves process mode when another outbound segment is selected. The
  /// selection itself is retained; only the managed rules are removed.
  static Future<void> deactivate(WidgetRef ref, int profileId) async {
    try {
      final current = await ProcessSplitStore.load(profileId);
      if (!current.enabled && current.managedIds.isEmpty) {
        return;
      }
      await publish(ref, profileId, current.copyWith(enabled: false));
    } catch (_) {
      // Switching the core mode must never be blocked by split storage.
    }
  }

  /// Re-applies a previously saved selection when the process segment is
  /// tapped directly. Returns false when there is nothing saved yet.
  static Future<bool> activateSaved(WidgetRef ref, int profileId) async {
    try {
      final data = await ProcessSplitStore.load(profileId);
      if (data.apps.isEmpty || data.exit.isEmpty) {
        return false;
      }
      if (ref.read(patchClashConfigProvider).mode != Mode.rule) {
        ref.read(setupActionProvider.notifier).changeMode(Mode.rule);
      }
      await publish(ref, profileId, data.copyWith(enabled: true));
      return true;
    } catch (_) {
      return false;
    }
  }
}
