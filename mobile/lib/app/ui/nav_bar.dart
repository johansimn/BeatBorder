// A window title bar for the phone's pages: the title centred in the Mac's title font, a back
// button on the left.

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/widgets.dart';

import 'mac_style.dart';

class MacNavBar extends StatelessWidget {
  const MacNavBar({super.key, required this.title, this.backTitle, this.trailing});

  final String title;
  final String? backTitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final canPop = Navigator.of(context).canPop();
    return Container(
      padding: EdgeInsets.only(top: top),
      decoration: BoxDecoration(
        color: style.windowBackground,
        border: Border(bottom: BorderSide(color: style.separator, width: 0.5)),
      ),
      child: SizedBox(
        height: 44,
        child: Stack(children: [
          Center(child: Semantics(header: true, child: Text(title, style: style.text(15, weight: FontWeight.w600)))),
          if (canPop)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Semantics(
                container: true,
                button: true,
                label: 'Back',
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).maybePop(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(children: [
                      Icon(CupertinoIcons.chevron_left, size: 20, color: style.accent),
                      if (backTitle != null) ...[
                        const SizedBox(width: 3),
                        Text(backTitle!, style: style.text(15, color: style.accent)),
                      ],
                    ]),
                  ),
                ),
              ),
            ),
          if (trailing != null) Positioned(right: 10, top: 0, bottom: 0, child: Center(child: trailing)),
        ]),
      ),
    );
  }
}
