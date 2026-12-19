import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// How the managed process rules interact with the subscription's own rules.
enum ProcessSplitMode {
  /// Selected processes go to [ProcessSplitData.exit], then a managed
  /// `MATCH,DIRECT` fallback sends every other connection direct.
  whitelist,

  /// Only the selected process rules are inserted; all other traffic keeps
  /// matching the subscription rules unchanged.
  overlay,
}

/// Persisted selection and the rule ids this feature owns for one profile.
///
/// The generated rules themselves live in the normal `rules` table. The ids
/// here let the panel replace or remove exactly its own rows without touching
/// rules written by the user or shipped by a subscription update.
class ProcessSplitData {
  const ProcessSplitData({
    this.enabled = false,
    this.mode = ProcessSplitMode.whitelist,
    this.exit = '',
    this.apps = const [],
    this.ruleIds = const [],
    this.matchId,
  });

  final bool enabled;
  final ProcessSplitMode mode;

  /// A proxy group, node name or built-in target such as `DIRECT`.
  final String exit;

  /// Process image names, e.g. `chrome.exe`, sorted for display.
  final List<String> apps;

  /// Every managed rule id, including [matchId] when present.
  final List<int> ruleIds;

  /// The managed `MATCH,DIRECT` fallback in whitelist mode.
  final int? matchId;

  Set<int> get managedIds => {...ruleIds, ?matchId};

  ProcessSplitData copyWith({
    bool? enabled,
    ProcessSplitMode? mode,
    String? exit,
    List<String>? apps,
    List<int>? ruleIds,
    int? matchId,
  }) {
    return ProcessSplitData(
      enabled: enabled ?? this.enabled,
      mode: mode ?? this.mode,
      exit: exit ?? this.exit,
      apps: apps ?? this.apps,
      ruleIds: ruleIds ?? this.ruleIds,
      matchId: matchId ?? this.matchId,
    );
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'mode': mode.name,
    'exit': exit,
    'apps': apps,
    'ruleIds': ruleIds,
    'matchId': matchId,
  };

  factory ProcessSplitData.fromJson(Map<String, Object?> json) {
    final modeName = json['mode'];
    return ProcessSplitData(
      enabled: json['enabled'] == true,
      mode: modeName == ProcessSplitMode.overlay.name
          ? ProcessSplitMode.overlay
          : ProcessSplitMode.whitelist,
      exit: json['exit'] is String ? json['exit'] as String : '',
      apps: [
        for (final item in (json['apps'] as List?) ?? const [])
          if (item is String) item,
      ],
      ruleIds: [
        for (final item in (json['ruleIds'] as List?) ?? const [])
          if (item is num) item.toInt(),
      ],
      matchId: json['matchId'] is num ? (json['matchId'] as num).toInt() : null,
    );
  }
}

/// Local persistence and Windows process enumeration for the split panel.
class ProcessSplitStore {
  ProcessSplitStore._();

  static const _prefsKey = 'process_split_v1';

  static Future<Map<String, ProcessSplitData>> _readAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) {
      return {};
    }
    try {
      final decoded = json.decode(raw);
      if (decoded is! Map) {
        return {};
      }
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is Map)
            entry.key as String: ProcessSplitData.fromJson(
              Map<String, Object?>.from(entry.value as Map),
            ),
      };
    } catch (_) {
      // A corrupted preferences value must never block the panel.
      return {};
    }
  }

  static Future<ProcessSplitData> load(int profileId) async {
    final all = await _readAll();
    return all['$profileId'] ?? const ProcessSplitData();
  }

  static Future<void> save(int profileId, ProcessSplitData data) async {
    final prefs = await SharedPreferences.getInstance();
    final all = await _readAll();
    all['$profileId'] = data;
    await prefs.setString(
      _prefsKey,
      json.encode({
        for (final entry in all.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  /// Lists distinct executable image names via `tasklist`.
  ///
  /// CSV output keeps parsing independent of the localized column labels.
  /// Image names are ASCII in practice, so Latin-1 decoding avoids a GBK
  /// code-page failure on localized Windows.
  static Future<List<String>> listWindowsProcesses() async {
    if (!Platform.isWindows) {
      return const [];
    }
    try {
      final result = await Process.run(
        'tasklist',
        const ['/fo', 'csv', '/nh'],
        stdoutEncoding: latin1,
        stderrEncoding: latin1,
      );
      if (result.exitCode != 0) {
        return const [];
      }
      final names = <String>{};
      final pattern = RegExp(
        r'^"([^"]+\.(?:exe|com|cmd|bat))"',
        caseSensitive: false,
      );
      for (final line in const LineSplitter().convert(
        result.stdout as String,
      )) {
        final match = pattern.firstMatch(line.trim());
        if (match != null) {
          names.add(match.group(1)!);
        }
      }
      final list = names.toList();
      list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      return list;
    } catch (_) {
      return const [];
    }
  }
}
