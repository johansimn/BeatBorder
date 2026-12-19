// The home screen is the Mac's menu bar menu (StatusMenu.swift): what's playing with the controls,
// Light On, Animation, Colors, the inline Glow slider, the Beat Sync status, Check for Updates… and
// Settings…. The Mac's submenus open in place.
//
// Android: a screen of its own; the light shines over it (and every other app) from the overlay.
// iOS: the screen is the light itself (black, the glow around the real edge and Dynamic Island),
// with the menu in a sheet that slides down to show the whole light.

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter/widgets.dart';

import '../../core/core.dart';
import '../../platform/platform.dart';
import '../actions.dart';
import '../controller.dart';
import '../demo_platform.dart';
import 'app_icon.dart';
import 'controls.dart';
import 'mac_style.dart';
import 'texts.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.controller, required this.actions, required this.onOpenSettings});

  final BeatBorderController controller;
  final AppActions actions;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final menu = StatusMenuView(controller: controller, actions: actions, onOpenSettings: onOpenSettings);
    if (controller.capabilities.inAppGlow) return _LightHome(controller: controller, menu: menu);
    final style = MacTheme.of(context);
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: style.windowBackground,
      child: ListView(
        padding: EdgeInsets.fromLTRB(16, media.padding.top + 12, 16, media.padding.bottom + 24),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Header(controller: controller),
                  const SizedBox(height: 14),
                  MenuPanel(child: menu),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The menu bar icon's job: tap to turn the light on or off.
class _Header extends StatelessWidget {
  const _Header({required this.controller});
  final BeatBorderController controller;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final on = controller.settings.enabled;
        return Semantics(
          container: true,
          button: true,
          label: 'BeatBorder',
          value: on ? 'Light on' : 'Light off',
          hint: 'Turn Light On or Off',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => controller.settings.enabled = !on,
            child: Row(
              children: [
                AppIcon(size: 52, on: on),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(Texts.appName, style: style.text(17, weight: FontWeight.w700)),
                      const SizedBox(height: 1),
                      Text(
                        on ? 'The light is on. Tap to turn it off.' : 'The light is off. Tap to turn it on.',
                        style: style.text(11, color: style.secondaryLabel),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// iOS: the light fills the screen; the menu sits in a sheet. Tapping the light hides or shows it.
class _LightHome extends StatefulWidget {
  const _LightHome({required this.controller, required this.menu});
  final BeatBorderController controller;
  final Widget menu;

  @override
  State<_LightHome> createState() => _LightHomeState();
}

class _LightHomeState extends State<_LightHome> {
  final _sheet = DraggableScrollableController();
  static const _collapsed = 0.14, _open = 0.62, _max = 0.9;

  void _toggle() {
    if (!_sheet.isAttached) return;
    final to = _sheet.size > (_collapsed + _open) / 2 ? _collapsed : _open;
    unawaited(_sheet.animateTo(to, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic));
  }

  @override
  void dispose() {
    _sheet.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final media = MediaQuery.of(context);
    // White status bar text over the black light screen, in either appearance.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Stack(
        children: [
          Positioned.fill(
            child: Semantics(
              container: true,
              button: true,
              label: 'Show or hide the controls',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggle,
                child: const ColoredBox(color: Color(0xFF000000)),
              ),
            ),
          ),
          DraggableScrollableSheet(
            controller: _sheet,
            initialChildSize: demoScreen == 'light' ? _collapsed : _open,
            minChildSize: _collapsed,
            maxChildSize: _max,
            snap: true,
            snapSizes: const [_collapsed, _open],
            builder: (context, scroll) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: MenuPanel(
                    sheet: true,
                    child: ListView(
                      controller: scroll,
                      padding: EdgeInsets.only(bottom: media.padding.bottom + 12),
                      children: [
                        Center(
                          child: Container(
                            margin: const EdgeInsets.only(top: 7, bottom: 5),
                            width: 36,
                            height: 5,
                            decoration: BoxDecoration(
                              color: style.tertiaryLabel,
                              borderRadius: BorderRadius.circular(2.5),
                            ),
                          ),
                        ),
                        widget.menu,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The menu's translucent rounded panel.
class MenuPanel extends StatelessWidget {
  const MenuPanel({super.key, required this.child, this.sheet = false});
  final Widget child;
  final bool sheet;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final radius = sheet ? const BorderRadius.vertical(top: Radius.circular(22)) : BorderRadius.circular(14);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: style.dark ? const Color(0xF2262626) : const Color(0xF7F4F4F4),
        borderRadius: radius,
        border: Border.all(color: style.dark ? const Color(0x24FFFFFF) : const Color(0x14000000), width: 0.5),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 20, offset: Offset(0, 6))],
      ),
      child: ClipRRect(borderRadius: radius, child: child),
    );
  }
}

/// StatusMenu.rebuild(), item for item.
class StatusMenuView extends StatefulWidget {
  const StatusMenuView({super.key, required this.controller, required this.actions, required this.onOpenSettings});

  final BeatBorderController controller;
  final AppActions actions;
  final VoidCallback onOpenSettings;

  @override
  State<StatusMenuView> createState() => _StatusMenuViewState();
}

class _StatusMenuViewState extends State<StatusMenuView> {
  bool _animationOpen = false;
  bool _colorsOpen = false;

  BeatBorderController get c => widget.controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(listenable: c, builder: (context, _) => _menu(context));
  }

  Widget _menu(BuildContext context) {
    final s = c.settings;
    final t = widget.actions.texts;
    final np = c.nowPlaying;
    final items = <Widget>[
      const SizedBox(height: 5),
      _nowPlayingItem(context, t),
      if (np.track != null || np.running) _ControlsItem(controller: c),
      const MenuSeparator(),
      MenuItemRow(title: Texts.lightOnMenu, checked: s.enabled, onTap: () => s.enabled = !s.enabled),
      MenuItemRow(
        title: Texts.animation,
        submenuOpen: _animationOpen,
        onTap: () => setState(() => _animationOpen = !_animationOpen),
      ),
      if (_animationOpen)
        _Submenu(
          children: [
            for (final m in AnimationMode.values)
              MenuItemRow(title: m.title, subtitle: m.subtitle, checked: s.mode == m, onTap: () => s.mode = m),
          ],
        ),
      MenuItemRow(
        title: Texts.colors,
        submenuOpen: _colorsOpen,
        onTap: () => setState(() => _colorsOpen = !_colorsOpen),
      ),
      if (_colorsOpen) _Submenu(children: _colorItems(context)),
      MenuSliderRow(
        title: Texts.glow,
        value: s.intensity,
        min: 0.2,
        max: 1.5,
        format: Texts.glowValue,
        onChanged: (v) => s.intensity = v,
      ),
      const MenuSeparator(),
      _beatSyncItem(t),
      if (np.access != PermissionStatus.granted && np.access != PermissionStatus.unsupported)
        MenuItemRow(title: Texts.allowRead(c.playerName), onTap: () => unawaited(widget.actions.allowNowPlaying())),
      const MenuSeparator(),
      MenuItemRow(
        title: Texts.checkForUpdates,
        onTap: () => unawaited(widget.actions.checkForUpdates(context, manual: true)),
      ),
      MenuItemRow(title: Texts.settingsMenu, onTap: widget.onOpenSettings),
      const SizedBox(height: 5),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: items);
  }

  List<Widget> _colorItems(BuildContext context) {
    final s = c.settings;
    return [
      for (final style in ColorStyle.values)
        MenuItemRow(
          title: style.title,
          subtitle: style.subtitle,
          checked: s.colorStyle == style,
          onTap: () => s.colorStyle = style,
        ),
      const MenuSeparator(),
      for (final src in ColorSource.values) ...[
        MenuItemRow(
          title: src.title,
          checked: s.colorSource == src,
          leading: Swatch(colors: c.swatchColors(src)),
          onTap: () => s.colorSource = src,
        ),
        if (src == ColorSource.custom || src == ColorSource.album) const MenuSeparator(),
      ],
      const MenuSeparator(),
      MenuItemRow(title: Texts.pickStart, onTap: () => unawaited(widget.actions.pickColor(context, 0))),
      MenuItemRow(title: Texts.pickEnd, onTap: () => unawaited(widget.actions.pickColor(context, 1))),
    ];
  }

  /// StatusMenu.nowPlayingItem.
  Widget _nowPlayingItem(BuildContext context, Texts t) {
    final np = c.nowPlaying;
    final track = np.track;
    if (track == null) {
      if (np.running) return MenuItemRow(title: Texts.notPlaying(c.playerName), enabled: false);
      final preferred = c.preferredPlayerName;
      if (preferred != null) {
        return MenuItemRow(title: Texts.openPlayer(preferred), onTap: () => unawaited(c.openPlayer()));
      }
      return MenuItemRow(title: t.installPlayer, enabled: false);
    }
    final style = MacTheme.of(context);
    return Semantics(
      label: Texts.nowPlayingLabel(track.title, track.artist),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(MenuItemRow.titleInset, 6, 14, 6),
        child: Row(
          children: [
            if (np.artwork != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.memory(np.artwork!, width: 34, height: 34, fit: BoxFit.cover, gaplessPlayback: true),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.text(13, weight: FontWeight.w700),
                  ),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.text(11, color: style.secondaryLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// StatusMenu.audioStatusItem: a status line, actionable when access is missing.
  Widget _beatSyncItem(Texts t) {
    final a = c.audio;
    final s = c.settings;
    final line = t.beatSyncLine(a, player: c.playerName, playerRunning: c.nowPlaying.running, mode: s.mode);
    IconData? icon;
    VoidCallback? action;
    switch (a.status) {
      case AudioStatusCode.listening:
        icon = CupertinoIcons.waveform;
      case AudioStatusCode.denied:
        icon = CupertinoIcons.exclamationmark_triangle;
        final androidPlayback = t.phone == Phone.android && a.input == AudioInput.playback;
        action = androidPlayback
            ? () => c.sync.setValue('audioInput', AudioInput.microphone.name)
            : widget.actions.openAppSettings;
      case AudioStatusCode.needsPermission || AudioStatusCode.needsConsent:
        icon = CupertinoIcons.exclamationmark_triangle;
        action = widget.actions.requestAudio;
      case AudioStatusCode.failed:
        icon = CupertinoIcons.exclamationmark_triangle;
      default:
        break;
    }
    return MenuItemRow(title: line, icon: icon, enabled: action != null, onTap: action);
  }
}

/// Submenu items, indented under their parent.
class _Submenu extends StatelessWidget {
  const _Submenu({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 2, 10, 4),
      decoration: BoxDecoration(
        color: style.dark ? const Color(0x0FFFFFFF) : const Color(0x0A000000),
        borderRadius: BorderRadius.circular(9),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }
}

/// A menu item: check mark column, optional image, title (and subtitle), submenu arrow.
class MenuItemRow extends StatefulWidget {
  const MenuItemRow({
    super.key,
    required this.title,
    this.subtitle,
    this.checked = false,
    this.enabled = true,
    this.leading,
    this.icon,
    this.submenuOpen,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final bool checked;
  final bool enabled;
  final Widget? leading;
  final IconData? icon;

  /// Non-null for an item with a submenu (whether it's open).
  final bool? submenuOpen;
  final VoidCallback? onTap;

  /// Where titles start: after the check mark column.
  static const titleInset = 26.0;

  @override
  State<MenuItemRow> createState() => _MenuItemRowState();
}

class _MenuItemRowState extends State<MenuItemRow> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final enabled = widget.enabled && widget.onTap != null;
    final fg = _down ? const Color(0xFFFFFFFF) : (widget.enabled ? style.label : style.tertiaryLabel);
    final secondary = _down ? const Color(0xD9FFFFFF) : style.secondaryLabel;
    return Semantics(
      container: true,
      button: widget.onTap != null,
      enabled: widget.enabled,
      checked: widget.submenuOpen == null && widget.onTap != null ? widget.checked : null,
      expanded: widget.submenuOpen,
      label: widget.subtitle == null ? widget.title : '${widget.title}, ${widget.subtitle}',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: () => setState(() => _down = false),
        onTap: enabled ? widget.onTap : null,
        child: Container(
          constraints: BoxConstraints(minHeight: widget.subtitle == null ? 34 : 44),
          margin: const EdgeInsets.symmetric(horizontal: 5),
          padding: const EdgeInsets.only(right: 10),
          decoration: BoxDecoration(color: _down ? style.accent : null, borderRadius: BorderRadius.circular(7)),
          child: Row(
            children: [
              SizedBox(
                width: MenuItemRow.titleInset - 5,
                child: widget.checked ? Center(child: Icon(CupertinoIcons.checkmark, size: 12, color: fg)) : null,
              ),
              if (widget.icon != null) ...[Icon(widget.icon, size: 14, color: fg), const SizedBox(width: 6)],
              if (widget.leading != null) ...[widget.leading!, const SizedBox(width: 8)],
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.title, style: style.body.copyWith(color: fg)),
                      if (widget.subtitle != null) Text(widget.subtitle!, style: style.text(11, color: secondary)),
                    ],
                  ),
                ),
              ),
              if (widget.submenuOpen != null) MacDisclosure(open: widget.submenuOpen!, color: fg),
            ],
          ),
        ),
      ),
    );
  }
}

class MenuSeparator extends StatelessWidget {
  const MenuSeparator({super.key});

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 5),
      child: SizedBox(
        height: 1,
        child: ColoredBox(color: style.dark ? const Color(0x1FFFFFFF) : const Color(0x1A000000)),
      ),
    );
  }
}

/// SliderRow: a labelled slider inside the menu (11 pt label, 10 pt value, the slider below).
class MenuSliderRow extends StatelessWidget {
  const MenuSliderRow({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
  });

  final String title;
  final double value, min, max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final text = format(value);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 18, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: style.text(11, weight: FontWeight.w500, color: style.secondaryLabel),
                ),
              ),
              Text(text, style: style.text(10, color: style.tertiaryLabel, mono: true)),
            ],
          ),
          MacSlider(value: value, min: min, max: max, onChanged: onChanged, semanticLabel: title, format: format),
        ],
      ),
    );
  }
}

/// Previous · Play/Pause · Next, centred (StatusMenu.controlsItem).
class _ControlsItem extends StatelessWidget {
  const _ControlsItem({required this.controller});
  final BeatBorderController controller;

  @override
  Widget build(BuildContext context) {
    final playing = controller.nowPlaying.track?.isPlaying ?? false;
    Widget b(IconData icon, String label, double size, PlayerCommand cmd) =>
        _TransportButton(icon: icon, label: label, size: size, onTap: () => unawaited(controller.command(cmd)));
    return SizedBox(
      height: 40,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          b(CupertinoIcons.backward_fill, Texts.previousTrack, 14, PlayerCommand.previous),
          const SizedBox(width: 8),
          b(
            playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
            playing ? Texts.pause : Texts.play,
            17,
            PlayerCommand.playPause,
          ),
          const SizedBox(width: 8),
          b(CupertinoIcons.forward_fill, Texts.nextTrack, 14, PlayerCommand.next),
        ],
      ),
    );
  }
}

class _TransportButton extends StatelessWidget {
  const _TransportButton({required this.icon, required this.label, required this.size, required this.onTap});
  final IconData icon;
  final String label;
  final double size;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 36,
          child: Center(
            child: Icon(icon, size: size * 1.2, color: style.label),
          ),
        ),
      ),
    );
  }
}
