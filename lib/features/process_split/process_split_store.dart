import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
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

  /// Enumerates running apps with friendly names, window titles and cached
  /// icons via a single Windows PowerShell/CIM pass.
  ///
  /// The script writes UTF-8 JSON itself so localized titles are not subject
  /// to the console code page; icon PNGs are cached under the temp directory.
  /// Falls back to bare `tasklist` image names when PowerShell is unavailable.
  static Future<List<ProcessApp>> listWindowsApps() async {
    if (!Platform.isWindows) {
      return const [];
    }
    try {
      final temp = Directory.systemTemp;
      final jsonPath = p.join(temp.path, 'flclash_processes.json');
      final iconDir = Directory(p.join(temp.path, 'flclash_icons'));
      await iconDir.create(recursive: true);

      await Process.run(
        'powershell.exe',
        const [
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          _processScript,
        ],
        environment: {
          ...Platform.environment,
          'FLCLASH_PROC_JSON': jsonPath,
          'FLCLASH_ICON_DIR': iconDir.path,
        },
      );

      final file = File(jsonPath);
      if (await file.exists()) {
        var text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
        if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
          text = text.substring(1);
        }
        final decoded = jsonDecode(text);
        final rows = decoded is List
            ? decoded
            : decoded is Map
            ? [decoded]
            : const [];
        final apps = <ProcessApp>[];
        for (final row in rows) {
          if (row is! Map) {
            continue;
          }
          final exe = row['exe'] as String?;
          if (exe == null || exe.isEmpty) {
            continue;
          }
          String? optional(String key) {
            final value = row[key];
            return value is String && value.isNotEmpty ? value : null;
          }

          apps.add(
            ProcessApp(
              exe: exe,
              path: optional('path'),
              label: (optional('label') ?? '').trim(),
              windowTitle: (optional('title') ?? '').trim(),
              hasWindow: row['window'] == true,
              iconPath: optional('icon'),
            ),
          );
        }
        if (apps.isNotEmpty) {
          return apps;
        }
      }
    } catch (_) {
      // Fall through to the ASCII-safe tasklist enumeration.
    }
    return [for (final name in await _tasklistNames()) ProcessApp(exe: name)];
  }

  /// Distinct executable image names from `tasklist`, used as a fallback.
  static Future<List<String>> _tasklistNames() async {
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

  static const _processScript = r'''
$ErrorActionPreference = 'SilentlyContinue'
$out = $env:FLCLASH_PROC_JSON
$iconDir = $env:FLCLASH_ICON_DIR
New-Item -ItemType Directory -Force -Path $iconDir | Out-Null
Add-Type -AssemblyName System.Drawing
$titles = @{}
$handles = @{}
Get-Process | ForEach-Object {
  try {
    if ($_.MainWindowHandle -ne 0) {
      $handles[$_.Id] = $true
      if ($_.MainWindowTitle) { $titles[$_.Id] = $_.MainWindowTitle }
    }
  } catch {}
}
$map = @{}
foreach ($p in (Get-CimInstance Win32_Process)) {
  $name = $p.Name
  if (-not $name -or $name -notmatch '\.(exe|com|cmd|bat)$') { continue }
  $key = $name.ToLowerInvariant()
  $pidValue = 0
  try { $pidValue = [int]$p.ProcessId } catch {}
  $title = ''
  if ($titles.ContainsKey($pidValue)) { $title = $titles[$pidValue] }
  $hasWindow = $handles.ContainsKey($pidValue)
  if (-not $map.ContainsKey($key)) {
    $path = $p.ExecutablePath
    $desc = ''
    if ($path -and (Test-Path -LiteralPath $path)) {
      try {
        $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path)
        if ($vi.FileDescription) { $desc = $vi.FileDescription.Trim() }
      } catch {}
    }
    $icon = ''
    if ($path -and (Test-Path -LiteralPath $path)) {
      try {
        $ticks = (Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks
        $sha = [System.Security.Cryptography.SHA1]::Create()
        $hashBytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($path.ToLowerInvariant() + $ticks))
        $hash = ([BitConverter]::ToString($hashBytes) -replace '-', '').Substring(0, 20)
        $png = Join-Path $iconDir ($hash + '.png')
        if (-not (Test-Path -LiteralPath $png)) {
          $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($path)
          $bmp = $ico.ToBitmap()
          $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
          $bmp.Dispose()
          $ico.Dispose()
        }
        if (Test-Path -LiteralPath $png) { $icon = $png }
      } catch {}
    }
    $map[$key] = [PSCustomObject]@{
      exe = $name
      path = $path
      label = $desc
      title = $title
      window = $hasWindow
      icon = $icon
    }
  } else {
    $item = $map[$key]
    if (-not $item.window -and $hasWindow) { $item.window = $true }
    if (-not $item.title -and $title) { $item.title = $title }
  }
}
$jsonText = ($map.Values | Sort-Object exe | ConvertTo-Json -Compress -Depth 3)
if (-not $jsonText) { $jsonText = '[]' }
[IO.File]::WriteAllText($out, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
''';
}

/// A process image shown in the picker. Selected apps that are not running
/// are represented with [running] false so they can still be removed.
class ProcessApp {
  const ProcessApp({
    required this.exe,
    this.path,
    this.label = '',
    this.windowTitle = '',
    this.hasWindow = false,
    this.iconPath,
    this.running = true,
  });

  /// Image name used by `PROCESS-NAME`, e.g. `chrome.exe`.
  final String exe;
  final String? path;

  /// Friendly file description, falling back to [exe].
  final String label;
  final String windowTitle;
  final bool hasWindow;
  final String? iconPath;
  final bool running;

  String get displayName => label.isNotEmpty ? label : exe;
}

/// Whether a profile has an active managed process split, used to highlight
/// the outbound segment. Errors resolve to false so the dashboard never fails.
final processSplitEnabledProvider = FutureProvider.family<bool, int>((
  ref,
  profileId,
) async {
  try {
    final data = await ProcessSplitStore.load(profileId);
    return data.enabled && data.apps.isNotEmpty;
  } catch (_) {
    return false;
  }
});
