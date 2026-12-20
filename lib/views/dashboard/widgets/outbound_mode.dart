import 'dart:async';
import 'dart:io' show Platform;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/process_split/process_split_actions.dart';
import 'package:fl_clash/features/process_split/process_split_sheet.dart';
import 'package:fl_clash/features/process_split/process_split_store.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import 'card.dart';

Glyph outboundModeGlyphOf(Mode mode) => switch (mode) {
  Mode.rule => AppGlyphs.rules,
  Mode.global => AppGlyphs.proxies,
  Mode.direct => AppGlyphs.target,
};

bool _hasNoProfile(WidgetRef ref) =>
    ref.watch(currentProfileProvider.select((profile) => profile == null));

/// With no profile there are no rules or proxies, so every mode goes direct.
class _NoProfileNote extends StatelessWidget {
  const _NoProfileNote({required this.style, required this.maxLines});

  final TextStyle style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        context.appLocalizations.noProfileDirect,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

void changeOutboundMode(WidgetRef ref, Mode mode) {
  if (ref.read(patchClashConfigProvider).mode == mode) return;
  ref.read(setupActionProvider.notifier).changeMode(mode);
}

/// Selecting rule/global/direct leaves process mode: the core mode changes and
/// the managed process block is removed while the app selection is retained.
void selectCoreMode(WidgetRef ref, int? profileId, Mode mode) {
  changeOutboundMode(ref, mode);
  if (profileId != null) {
    unawaited(ProcessSplitActions.deactivate(ref, profileId));
  }
}

/// Tapping the process segment re-applies a saved setup directly; the active
/// segment (or a first run without a saved exit/apps) opens the editor.
Future<void> onProcessSegmentTap(
  BuildContext context,
  WidgetRef ref,
  int? profileId,
  bool active,
) async {
  if (active || profileId == null) {
    await showProcessSplitSheet(context);
    return;
  }
  final restored = await ProcessSplitActions.activateSaved(ref, profileId);
  if (!restored && context.mounted) {
    await showProcessSplitSheet(context);
  }
}

class OutboundModeCard extends ConsumerWidget {
  const OutboundModeCard({super.key});

  static const _outer = 26.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(
      patchClashConfigProvider.select((state) => state.mode),
    );
    final tone = DashboardColors.of(context).tone;
    final style = AppTextStyle.footnote.of(context, emphasized: true);
    final noProfile = _hasNoProfile(ref);
    final showProcess = !noProfile && Platform.isWindows;
    final profileId = ref.watch(currentProfileIdProvider);
    final splitActive = profileId == null
        ? false
        : ref.watch(processSplitEnabledProvider(profileId)).value ?? false;
    return DashboardCard(
      semanticLabel: context.appLocalizations.outboundMode,
      child: Column(
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.split,
            title: context.appLocalizations.outbound,
          ),
          const SizedBox(height: 12),
          if (noProfile)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: _NoProfileNote(
                style: AppTextStyle.body.of(context),
                maxLines: 2,
              ),
            )
          else
            ConnectedButtonGroup(
              children: [
                for (final (index, item) in Mode.values.indexed)
                  Expanded(
                    child: ConnectedButton(
                      selected: !splitActive && item == mode,
                      first: index == 0,
                      last: index == Mode.values.length - 1 && !showProcess,
                      outer: _outer,
                      inner: 12,
                      background: tone,
                      semanticLabel: item.label,
                      onTap: () => selectCoreMode(ref, profileId, item),
                      builder: (foreground) => SizedBox(
                        height: 52,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 2,
                          children: [
                            GlyphIcon(
                              outboundModeGlyphOf(item),
                              size: 18,
                              color: foreground,
                            ),
                            Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style.copyWith(color: foreground),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (showProcess)
                  Expanded(
                    child: ProcessSegmentButton(
                      active: splitActive,
                      outer: _outer,
                      vertical: true,
                      labelStyle: style,
                      onTap: () => unawaited(
                        onProcessSegmentTap(
                          context,
                          ref,
                          profileId,
                          splitActive,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// The desktop control row's mode switch; its buttons sit as far in from the
/// card's ends as from its edges so their corners stay concentric.
class OutboundModeBar extends ConsumerWidget {
  const OutboundModeBar({super.key});

  static const _inset = 8.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = DashboardDensityScope.of(context);
    final mode = ref.watch(
      patchClashConfigProvider.select((state) => state.mode),
    );
    final appLocalizations = context.appLocalizations;
    final outer = dashboardCardRadius(density) - _inset;
    final style = AppTextStyle.subheadline.of(context, emphasized: true);
    final noProfile = _hasNoProfile(ref);
    final showProcess = !noProfile && Platform.isWindows;
    final profileId = ref.watch(currentProfileIdProvider);
    final splitActive = profileId == null
        ? false
        : ref.watch(processSplitEnabledProvider(profileId)).value ?? false;
    return DashboardCard(
      semanticLabel: appLocalizations.outboundMode,
      padding: EdgeInsetsDirectional.fromSTEB(
        dashboardCardPadding(density).left,
        _inset,
        _inset,
        _inset,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: 16,
          children: [
            GlyphIcon(
              AppGlyphs.split,
              size: 18,
              color: context.colorScheme.onSurfaceVariant,
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth / 4),
              child: Text(
                appLocalizations.outbound,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DashboardText.cardTitle(context),
              ),
            ),
            Expanded(
              child: noProfile
                  ? _NoProfileNote(
                      style: AppTextStyle.subheadline.of(context),
                      maxLines: 1,
                    )
                  : ConnectedButtonGroup(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, item) in Mode.values.indexed)
                          Expanded(
                            child: ConnectedButton(
                              selected: !splitActive && item == mode,
                              first: index == 0,
                              last:
                                  index == Mode.values.length - 1 &&
                                  !showProcess,
                              outer: outer,
                              inner: 10,
                              background: DashboardColors.of(context).tone,
                              semanticLabel: item.label,
                              onTap: () => selectCoreMode(ref, profileId, item),
                              builder: (foreground) => Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                spacing: 6,
                                children: [
                                  GlyphIcon(
                                    outboundModeGlyphOf(item),
                                    size: 18,
                                    color: foreground,
                                  ),
                                  Flexible(
                                    child: Text(
                                      item.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: style.copyWith(color: foreground),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (showProcess)
                          Expanded(
                            child: ProcessSegmentButton(
                              active: splitActive,
                              outer: outer,
                              vertical: false,
                              labelStyle: style,
                              onTap: () => unawaited(
                                onProcessSegmentTap(
                                  context,
                                  ref,
                                  profileId,
                                  splitActive,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The mutually exclusive process segment. Its [active] state is derived from
/// the managed split block; the core itself stays in rule mode underneath.
class ProcessSegmentButton extends StatelessWidget {
  const ProcessSegmentButton({
    super.key,
    required this.active,
    required this.onTap,
    required this.outer,
    required this.vertical,
    required this.labelStyle,
  });

  final bool active;
  final VoidCallback onTap;
  final double outer;
  final bool vertical;
  final TextStyle labelStyle;

  @override
  Widget build(BuildContext context) {
    final label = context.appLocalizations.processSplitSegment;
    return ConnectedButton(
      selected: active,
      first: false,
      last: true,
      outer: outer,
      inner: vertical ? 12 : 10,
      background: DashboardColors.of(context).tone,
      semanticLabel: label,
      onTap: onTap,
      builder: (foreground) {
        final icon = GlyphIcon(AppGlyphs.appsList, size: 18, color: foreground);
        final text = Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: labelStyle.copyWith(color: foreground),
        );
        if (vertical) {
          return SizedBox(
            height: 52,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 2,
              children: [icon, text],
            ),
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            icon,
            Flexible(child: text),
          ],
        );
      },
    );
  }
}
