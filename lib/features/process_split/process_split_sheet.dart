import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/clash_config.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'process_split_store.dart';

/// Opens the desktop per-process split sheet from the outbound dashboard.
Future<void> showProcessSplitSheet(BuildContext context) {
  return showNestedSheet<void>(
    context,
    builder: (_) => const ProcessSplitSheet(),
  );
}

class ProcessSplitSheet extends ConsumerStatefulWidget {
  const ProcessSplitSheet({super.key});

  @override
  ConsumerState<ProcessSplitSheet> createState() => _ProcessSplitSheetState();
}

class _ProcessSplitSheetState extends ConsumerState<ProcessSplitSheet> {
  int? _profileId;
  ProcessSplitData _initial = const ProcessSplitData();
  ProcessSplitData _data = const ProcessSplitData();
  List<String> _processes = const [];
  String _query = '';
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final profileId = ref.read(currentProfileIdProvider);
    if (profileId == null) {
      if (mounted) {
        setState(() => _loading = false);
      }
      return;
    }

    // Make sure the rule list has emitted once before a save diffs against it.
    await ref
        .read(profileRulesProvider(profileId).future)
        .catchError((_) => const <Rule>[]);

    final stored = await ProcessSplitStore.load(profileId);
    final processes = await ProcessSplitStore.listWindowsProcesses();
    var data = stored;
    if (data.exit.isEmpty) {
      final config = ref.read(clashConfigProvider(profileId)).value;
      final groups = config?.proxyGroups ?? const [];
      if (groups.isNotEmpty) {
        data = data.copyWith(exit: groups.first.name);
      }
    }

    if (!mounted) {
      return;
    }
    setState(() {
      _profileId = profileId;
      _initial = data;
      _data = data;
      _processes = processes;
      _loading = false;
    });
  }

  bool get _dirty {
    if (_initial.enabled != _data.enabled ||
        _initial.mode != _data.mode ||
        _initial.exit != _data.exit) {
      return true;
    }
    final initialApps = _initial.apps.toSet();
    final currentApps = _data.apps.toSet();
    return initialApps.length != currentApps.length ||
        initialApps.any((app) => !currentApps.contains(app));
  }

  bool get _canApply {
    if (_saving || !_dirty) {
      return false;
    }
    if (!_data.enabled) {
      return true;
    }
    return _data.exit.isNotEmpty && _data.apps.isNotEmpty;
  }

  void _toggleEnabled(bool value) {
    setState(() => _data = _data.copyWith(enabled: value));
  }

  void _setMode(ProcessSplitMode mode) {
    setState(() => _data = _data.copyWith(mode: mode));
  }

  void _toggleApp(String name) {
    final apps = _data.apps.toSet();
    if (!apps.add(name)) {
      apps.remove(name);
    }
    setState(() => _data = _data.copyWith(apps: apps.toList()));
  }

  Future<void> _pickExit() async {
    final profileId = _profileId;
    if (profileId == null) {
      return;
    }
    ClashConfig? config;
    try {
      config = await ref.read(clashConfigProvider(profileId).future);
    } catch (_) {
      config = null;
    }
    final groups = config?.proxyGroups ?? const [];
    if (!mounted) {
      return;
    }
    final l10n = context.appLocalizations;
    final selected = await showNestedSheet<String>(
      context,
      builder: (sheetContext) => SelectionSheet<String>(
        title: l10n.processSplitExit,
        sections: [
          SelectionSection<String>(
            label: l10n.basicStrategy,
            items: const ['DIRECT'],
          ),
          SelectionSection<String>(
            label: l10n.ruleTarget,
            items: [for (final group in groups) group.name],
          ),
        ],
        labelBuilder: (item) => item == 'DIRECT' ? l10n.direct : item,
        selectedOf: (_) => _data.exit,
        onSelected: (value) => Navigator.of(sheetContext).pop(value),
      ),
    );
    if (selected != null) {
      setState(() => _data = _data.copyWith(exit: selected));
    }
  }

  Future<void> _apply() async {
    final profileId = _profileId;
    if (profileId == null || !_canApply) {
      return;
    }
    setState(() => _saving = true);

    final rulesNotifier = ref.read(profileRulesProvider(profileId).notifier);
    final currentIds =
        ref.read(profileRulesProvider(profileId)).value?.map((rule) {
          return rule.id;
        }).toSet() ??
        const <int>{};

    final staleIds = _data.managedIds.where(currentIds.contains);
    if (staleIds.isNotEmpty) {
      rulesNotifier.delAll(staleIds);
    }

    final ProcessSplitData saved;
    if (_data.enabled && _data.apps.isNotEmpty && _data.exit.isNotEmpty) {
      final apps = [..._data.apps]
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      final rules = <Rule>[
        for (final exe in apps) Rule.parse('PROCESS-NAME,$exe,${_data.exit}'),
        if (_data.mode == ProcessSplitMode.whitelist)
          Rule.parse('MATCH,DIRECT'),
      ];
      rulesNotifier.putAll(rules);
      saved = ProcessSplitData(
        enabled: true,
        mode: _data.mode,
        exit: _data.exit,
        apps: apps,
        ruleIds: [for (final rule in rules) rule.id],
        matchId: _data.mode == ProcessSplitMode.whitelist
            ? rules.last.id
            : null,
      );
    } else {
      // Disabling or saving with no selected app removes the managed block.
      saved = ProcessSplitData(
        enabled: false,
        mode: _data.mode,
        exit: _data.exit,
        apps: _data.apps,
      );
    }

    await ProcessSplitStore.save(profileId, saved);
    if (!mounted) {
      return;
    }
    ref
        .read(setupActionProvider.notifier)
        .applyProfileDebounce(force: true, silence: true);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;

    if (_loading) {
      return Scaffold(
        title: l10n.processSplitTitle,
        body: Center(child: Text(l10n.processSplitLoading)),
      );
    }

    if (_profileId == null) {
      return Scaffold(
        title: l10n.processSplitTitle,
        body: Center(child: Text(l10n.noProfileDirect)),
      );
    }

    final query = _query.trim().toLowerCase();
    final selected = _data.apps.toSet();
    final visible =
        _processes
            .where(
              (name) => query.isEmpty || name.toLowerCase().contains(query),
            )
            .toList()
          ..sort((a, b) {
            final rankA = selected.contains(a) ? 0 : 1;
            final rankB = selected.contains(b) ? 0 : 1;
            if (rankA != rankB) {
              return rankA - rankB;
            }
            return a.toLowerCase().compareTo(b.toLowerCase());
          });

    return Scaffold(
      title: l10n.processSplitTitle,
      confirmationAction: _canApply
          ? IconButtonData(
              glyph: AppGlyphs.check,
              tooltip: l10n.save,
              onPressed: _apply,
            )
          : null,
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.contentTopPadding,
          bottom: 20 + context.bottomInset,
        ),
        children: [
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.appsList),
            title: Text(l10n.processSplitEnable),
            onPressed: () => _toggleEnabled(!_data.enabled),
            trailing: IgnorePointer(
              child: Switch(value: _data.enabled, onChanged: (_) {}),
            ),
          ),
          if (_data.enabled) ...[
            const SizedBox(height: 12),
            DecorationListItem(
              title: Text(l10n.processSplitModeWhitelist),
              subtitle: Text(
                l10n.processSplitWhitelistNotice,
                style: AppTextStyle.footnote.of(context),
              ),
              isSelected: _data.mode == ProcessSplitMode.whitelist,
              trailing: _data.mode == ProcessSplitMode.whitelist
                  ? const SelectionCheck()
                  : null,
              onPressed: () => _setMode(ProcessSplitMode.whitelist),
            ),
            DecorationListItem(
              title: Text(l10n.processSplitModeOverlay),
              isSelected: _data.mode == ProcessSplitMode.overlay,
              trailing: _data.mode == ProcessSplitMode.overlay
                  ? const SelectionCheck()
                  : null,
              onPressed: () => _setMode(ProcessSplitMode.overlay),
            ),
            const SizedBox(height: 12),
            DecorationListItem(
              title: Text(l10n.processSplitExit),
              subtitle: Text(
                _data.exit.isEmpty ? '—' : _data.exit,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const GlyphIcon(AppGlyphs.chevronForward),
              onPressed: _pickExit,
            ),
            const SizedBox(height: 12),
            TextField(
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: l10n.processSplitSearchHint,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Text(
                '${l10n.processSplitSelected} · ${_data.apps.length}',
                style: AppTextStyle.footnote.of(context),
              ),
            ),
            for (final name in visible)
              DecorationListItem(
                title: Text(name),
                isSelected: selected.contains(name),
                trailing: selected.contains(name)
                    ? const SelectionCheck()
                    : null,
                onPressed: () => _toggleApp(name),
              ),
            if (visible.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(child: Text(l10n.processSplitEmpty)),
              ),
          ],
        ],
      ),
    );
  }
}
