// The Settings window (SettingsWindow.swift's SettingsView): the same sections in the same order,
// the same labels, ranges, value formats and captions. Rows for features a phone doesn't have stay
// visible but disabled, with the reason underneath (the Linux port does the same).

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/widgets.dart';

import '../../core/core.dart';
import '../../platform/platform.dart';
import '../actions.dart';
import '../controller.dart';
import 'controls.dart';
import 'mac_style.dart';
import 'nav_bar.dart';
import 'texts.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.controller, required this.actions});

  final BeatBorderController controller;
  final AppActions actions;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return ColoredBox(
      color: style.windowBackground,
      child: Column(children: [
        MacNavBar(title: 'Settings', backTitle: Texts.appName),
        Expanded(child: SettingsView(controller: controller, actions: actions)),
      ]),
    );
  }
}

/// The form itself (what the Mac's window shows below its title bar).
class SettingsView extends StatelessWidget {
  const SettingsView({
    super.key,
    required this.controller,
    required this.actions,
    this.scrollController,
    this.showReasons = true,
  });

  final BeatBorderController controller;
  final AppActions actions;
  final ScrollController? scrollController;

  /// Show why a row is disabled under its label. Off only for the layout comparison with the Mac's
  /// window, which has no such lines.
  final bool showReasons;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => MacForm(controller: scrollController, children: _sections(context)),
    );
  }

  List<Widget> _sections(BuildContext context) {
    String? r(String? reason) => showReasons ? reason : null;
    final c = controller;
    final s = c.settings;
    final style = MacTheme.of(context);
    final t = actions.texts;
    final caps = c.capabilities;
    final android = t.phone == Phone.android;

    return [
      MacSection(first: true, header: Texts.general, rows: [
        MacToggleRow(label: Texts.lightOn, value: s.enabled, onChanged: (v) => s.enabled = v),
        MacPopUpRow<MusicSource>(
          label: Texts.musicFrom,
          value: s.musicSource,
          enabled: t.musicFromReason == null,
          caption: r(t.musicFromReason),
          displayTitle: t.musicFromReason == null ? null : MusicSource.appleMusic.title,
          choices: [for (final m in MusicSource.values) MacChoice(m, m.title)],
          onChanged: (v) => s.musicSource = v,
        ),
        MacToggleRow(
          label: t.launchAtLogin,
          value: caps.launchAtLogin && c.sync.boolValue('launchAtLogin'),
          enabled: caps.launchAtLogin,
          caption: caps.launchAtLogin ? null : r(t.launchAtLoginReason),
          onChanged: (v) => c.sync.setValue('launchAtLogin', v),
        ),
        MacToggleRow(label: Texts.showInDock, value: false, enabled: false, caption: r(t.showInDockReason), onChanged: (_) {}),
        MacToggleRow(label: Texts.miniPlayer, value: s.miniPlayer, onChanged: (v) => s.miniPlayer = v),
      ]),
      MacSection(header: Texts.light, rows: [
        MacRadioGroup<AnimationMode>(
          label: Texts.animation,
          selected: s.mode,
          choices: [for (final m in AnimationMode.values) MacChoice(m, m.title, subtitle: m.subtitle)],
          onChanged: (m) => s.mode = m,
        ),
        MacPopUpRow<ColorSource>(
          label: Texts.colors,
          value: s.colorSource,
          choices: [for (final src in ColorSource.values) MacChoice(src, src.title, swatch: c.swatchColors(src))],
          onChanged: (v) => s.colorSource = v,
        ),
        _ColorMatchRow(style: style, selected: s.colorStyle, onChanged: (v) => s.colorStyle = v),
        MacTextRow(s.colorStyle.subtitle),
        if (s.colorSource == ColorSource.album && s.colorStyle == ColorStyle.trueMatch)
          MacToggleRow(label: Texts.whiteCoverAccents, value: s.whiteCoverAccents, onChanged: (v) => s.whiteCoverAccents = v),
        if (s.colorSource == ColorSource.custom) ...[
          MacRow(
            label: Texts.gradientStart,
            trailing: MacColorWell(color: s.customA),
            onTap: () => actions.pickColor(context, 0),
          ),
          MacRow(
            label: Texts.gradientEnd,
            trailing: MacColorWell(color: s.customB),
            onTap: () => actions.pickColor(context, 1),
          ),
        ],
        MacSliderRow(
          label: Texts.glow,
          value: s.intensity,
          min: 0.2,
          max: 1.5,
          format: Texts.glowValue,
          onChanged: (v) => s.intensity = v,
        ),
        MacSliderRow(
          label: Texts.widthTitle(s.mode),
          value: s.thickness,
          min: 20,
          max: 500,
          format: Texts.widthValue,
          onChanged: (v) => s.thickness = v,
        ),
        MacToggleRow(
          label: Texts.movingLights,
          value: s.movingLights,
          enabled: s.mode != AnimationMode.lumn,
          onChanged: (v) => s.movingLights = v,
        ),
        MacToggleRow(
          label: Texts.equalizerEdges,
          value: s.equalizer,
          enabled: s.mode != AnimationMode.lumn && s.mode != AnimationMode.constellation,
          onChanged: (v) => s.equalizer = v,
        ),
      ]),
      MacSection(header: Texts.performance, rows: [
        MacPopUpRow<Quality>(
          label: Texts.quality,
          value: s.quality,
          choices: [for (final q in Quality.values) MacChoice(q, q.title)],
          onChanged: (v) => s.quality = v,
        ),
        MacTextRow(t.qualityNote(s.quality)),
        MacPopUpRow<FrameRateLimit>(
          label: Texts.frameRate,
          value: s.frameRateLimit,
          choices: [for (final r in FrameRateLimit.values) MacChoice(r, r.title)],
          onChanged: (v) => s.frameRateLimit = v,
        ),
        MacTextRow(t.frameRateNote(s.frameRateLimit)),
        MacPopUpRow<RenderResolution>(
          label: Texts.resolution,
          value: s.resolution,
          choices: [for (final r in RenderResolution.values) MacChoice(r, r.title)],
          onChanged: (v) => s.resolution = v,
        ),
        MacTextRow(t.resolutionNote(s.resolution)),
      ]),
      MacSection(header: Texts.theme, rows: [
        MacTextRow(t.themeCaption),
        MacButtonsRow(buttons: [
          MacButton(Texts.exportTheme, onPressed: caps.themeFiles ? () => actions.exportTheme(context) : null),
          MacButton(Texts.importTheme, onPressed: caps.themeFiles ? () => actions.importTheme(context) : null),
        ]),
      ]),
      MacSection(header: Texts.beat, rows: _beatRows(context, t, android)),
      MacSection(header: Texts.displays, rows: [
        MacPopUpRow<DisplayScope>(
          label: Texts.showOn,
          value: s.displays,
          enabled: false,
          caption: r(t.showOnReason),
          choices: [for (final d in DisplayScope.values) MacChoice(d, d.title)],
          onChanged: (_) {},
        ),
        MacToggleRow(label: Texts.hdrGlow, value: false, enabled: false, caption: r(Texts.hdrReason), onChanged: (_) {}),
        _hideFromCaptureRow(t, r),
      ]),
      MacSection(header: Texts.updates, rows: [
        MacToggleRow(
          label: Texts.autoCheck,
          value: c.sync.boolValue(Updater.autoKey),
          onChanged: (v) => c.sync.setValue(Updater.autoKey, v),
        ),
        MacTextRow(
          Texts.updatesCaption,
          trailing: MacButton(Texts.checkForUpdates, onPressed: () => actions.checkForUpdates(context, manual: true)),
        ),
      ]),
      MacSection(
        header: Texts.accessibility,
        rows: [MacToggleRow(label: Texts.reduceFlashing, value: s.reduceFlashing, onChanged: (v) => s.reduceFlashing = v)],
        footer: t.reduceFlashingFooter,
      ),
      if (!c.sync.boolValue('hideStarPrompt'))
        MacSection(extraTop: 1, rows: [
          _StarRow(
            onOpen: () => actions.openUrl(Uri.parse(Texts.starUrl)),
            onDismiss: () => c.sync.setValue('hideStarPrompt', true),
          ),
        ]),
    ];
  }

  Widget _hideFromCaptureRow(Texts t, String? Function(String?) r) {
    final c = controller;
    // Android 15+ and iOS report screen recording; the light hides itself while it runs.
    final available = c.capabilities.hideFromCapture || c.environment.screenRecording != null || c.isIOS;
    return MacToggleRow(
      label: Texts.hideFromCapture,
      value: available && c.settings.hideFromCapture,
      enabled: available,
      caption: r(t.hideFromCaptureNote(available: available)),
      onChanged: (v) => c.settings.hideFromCapture = v,
    );
  }

  List<Widget> _beatRows(BuildContext context, Texts t, bool android) {
    final c = controller;
    final s = c.settings;
    final a = c.audio;
    final mic = a.input == AudioInput.microphone || c.isIOS;
    final player = c.playerName;
    Widget? statusButton;
    switch (a.status) {
      case AudioStatusCode.denied:
        statusButton = android && !mic
            ? MacButton(Texts.useMicrophone, onPressed: () => c.sync.setValue('audioInput', AudioInput.microphone.name))
            : MacButton(Texts.openPrivacySettings, onPressed: () => actions.openAppSettings());
      case AudioStatusCode.needsPermission || AudioStatusCode.needsConsent:
        statusButton = MacButton(Texts.allowAudio, onPressed: () => actions.requestAudio());
      default:
        statusButton = null;
    }
    return [
      MacSliderRow(
        label: Texts.beatPunch,
        value: s.sensitivity,
        min: 0,
        max: 1,
        format: Texts.punchValue,
        onChanged: (v) => s.sensitivity = v,
      ),
      MacSliderRow(
        label: Texts.beatTiming,
        value: s.syncOffset,
        min: -100,
        max: 300,
        format: Texts.timingValue,
        onChanged: (v) => s.syncOffset = v,
      ),
      MacButtonsRow(buttons: [
        MacButton(Texts.earlier,
            onPressed: s.syncOffset <= -100
                ? null
                : () => s.syncOffset = (((s.syncOffset / 5).roundToDouble()) * 5 - 5).clamp(-100, 300).toDouble()),
        MacButton(Texts.later,
            onPressed: s.syncOffset >= 300
                ? null
                : () => s.syncOffset = (((s.syncOffset / 5).roundToDouble()) * 5 + 5).clamp(-100, 300).toDouble()),
        MacButton(Texts.reset, onPressed: s.syncOffset == 0 ? null : () => s.syncOffset = 0),
      ]),
      MacTextRow(t.latencyNote(player: player, latencyMs: mic ? 0 : a.latencyMs.round(), microphone: mic)),
      if (android)
        MacPopUpRow<AudioInput>(
          label: Texts.listenTo,
          value: a.input,
          choices: [for (final i in AudioInput.values) MacChoice(i, Texts.audioInputTitle(i))],
          onChanged: (v) => c.sync.setValue('audioInput', v.name),
        ),
      MacTextRow(t.beatStatus(a, player: player, mode: s.mode), caption: false, trailing: statusButton),
      if (a.message != null && (a.status == AudioStatusCode.denied || a.status == AudioStatusCode.needsConsent))
        MacTextRow(a.message!),
    ];
  }
}

/// "Color match" with the segmented picker under its label.
class _ColorMatchRow extends StatelessWidget {
  const _ColorMatchRow({required this.style, required this.selected, required this.onChanged});
  final MacStyle style;
  final ColorStyle selected;
  final ValueChanged<ColorStyle> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(FormMetrics.rowInset, 9, FormMetrics.rowInset, 10.5),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(height: 17, child: Align(alignment: Alignment.centerLeft, child: Text(Texts.colorMatch, style: style.body))),
          const SizedBox(height: 7.5),
          MacSegmented<ColorStyle>(
            choices: [for (final cs in ColorStyle.values) MacChoice(cs, cs.title)],
            selected: selected,
            onChanged: onChanged,
          ),
        ]),
      );
}

/// The star prompt: a star, the GitHub link and Dismiss, in caption size.
class _StarRow extends StatelessWidget {
  const _StarRow({required this.onOpen, required this.onDismiss});
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return SizedBox(
      height: FormMetrics.textRow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: FormMetrics.rowInset),
        child: Row(children: [
          Icon(CupertinoIcons.star, size: 11, color: style.secondaryLabel),
          const SizedBox(width: 8),
          Semantics(
            container: true,
            link: true,
            label: Texts.starLink,
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onOpen,
              child: TouchTarget(child: Text(Texts.starLink, style: style.text(10, color: style.link))),
            ),
          ),
          const Spacer(),
          MacLinkButton(Texts.dismiss, onPressed: onDismiss),
        ]),
      ),
    );
  }
}
