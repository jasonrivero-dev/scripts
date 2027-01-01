import 'package:material_ui/material_ui.dart';

const helpMaxWidth = 420.0;
const helpFontSize = 14.0;

class HelpTab {
  const HelpTab(this.label, this.help);

  final String label;
  final String help;
}

/// Tabs whose help shows while the mouse is anywhere on the tab, not only on its label.
class HelpTabBar extends StatefulWidget implements PreferredSizeWidget {
  const HelpTabBar({super.key, required this.tabs});

  final List<HelpTab> tabs;

  @override
  Size get preferredSize => const TabBar(tabs: [Tab(text: '')]).preferredSize;

  @override
  State<HelpTabBar> createState() => _HelpTabBarState();
}

class _HelpTabBarState extends State<HelpTabBar> {
  late final _tooltips = [
    for (final _ in widget.tabs) GlobalKey<TooltipState>(),
  ];

  void _onHover(bool entered, int index) {
    Tooltip.dismissAllToolTips();
    if (entered) _tooltips[index].currentState?.ensureTooltipVisible();
  }

  @override
  Widget build(BuildContext context) => TabBar(
    onHover: _onHover,
    tabs: [
      for (final (i, tab) in widget.tabs.indexed)
        // The tab bar reports the hover; the tooltip's own, on the label only, stays off.
        IgnorePointer(
          child: Tooltip(
            key: _tooltips[i],
            message: tab.help,
            triggerMode: TooltipTriggerMode.manual,
            constraints: const BoxConstraints(maxWidth: helpMaxWidth),
            padding: const EdgeInsets.all(12),
            textStyle: const TextStyle(
              color: Colors.white,
              fontSize: helpFontSize,
            ),
            child: Tab(text: tab.label),
          ),
        ),
    ],
  );
}
