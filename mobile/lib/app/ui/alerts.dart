// NSAlert for the phone: the app icon, a bold title, the informative text and the buttons, the
// first one the default (accent-filled), in a centred macOS 26 alert panel.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'app_icon.dart';
import 'controls.dart';
import 'mac_style.dart';
import 'texts.dart';

/// Shows an alert and returns the index of the button pressed (null when dismissed).
Future<int?> showMacAlert(BuildContext context,
    {required String title, required String message, List<String> buttons = const [Texts.ok]}) {
  final style = MacTheme.of(context);
  return showGeneralDialog<int>(
    context: context,
    barrierDismissible: false,
    barrierColor: const Color(0x66000000),
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (context, a1, a2) => MacTheme(
      style: style,
      child: _AlertPanel(title: title, message: message, buttons: buttons),
    ),
    transitionBuilder: (context, a, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
      child: ScaleTransition(scale: Tween(begin: 1.06, end: 1.0).animate(a), child: child),
    ),
  );
}

class _AlertPanel extends StatelessWidget {
  const _AlertPanel({required this.title, required this.message, required this.buttons});
  final String title;
  final String message;
  final List<String> buttons;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final size = MediaQuery.sizeOf(context);
    return Center(
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        label: title,
        child: Container(
          width: math.min(300, size.width - 48),
          constraints: BoxConstraints(maxHeight: size.height * 0.8),
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          decoration: BoxDecoration(
            color: style.dark ? const Color(0xFF2C2C2C) : const Color(0xFFF2F2F2),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: style.dark ? const Color(0x33FFFFFF) : const Color(0x1A000000), width: 0.5),
            boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 40, offset: Offset(0, 16))],
          ),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Center(child: AppIcon(size: 64)),
            const SizedBox(height: 14),
            Text(title, textAlign: TextAlign.center, style: style.text(13, weight: FontWeight.w700)),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Text(message, textAlign: TextAlign.center, style: style.text(11, color: style.label, height: 1.3)),
              ),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < buttons.length; i++)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 2),
                child: _AlertButton(
                  title: buttons[i],
                  prominent: i == 0,
                  onPressed: () => Navigator.of(context).pop(i),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _AlertButton extends StatelessWidget {
  const _AlertButton({required this.title, required this.prominent, required this.onPressed});
  final String title;
  final bool prominent;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: MacButton(title, onPressed: onPressed, large: true, prominent: prominent),
      );
}
