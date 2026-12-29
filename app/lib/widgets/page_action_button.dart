import 'package:flutter/material.dart';
import '../jarvis/controls.dart';
import '../services/codex_client.dart';

/// A named, reversible UI action. The tooltip is also its spoken name.
/// Mutations requiring confirmation belong to the page's guarded actions.
class PageActionButton extends StatefulWidget {
  final CodexClient client;
  final String tooltip;
  final Widget icon;
  final VoidCallback? onPressed;
  final String response;
  final List<String> aliases;

  const PageActionButton({
    super.key,
    required this.client,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.response,
    this.aliases = const [],
  });

  @override
  State<PageActionButton> createState() => _PageActionButtonState();
}

class _PageActionButtonState extends State<PageActionButton> {
  @override
  void initState() {
    super.initState();
    JarvisControls.of(widget.client).bind(this, _actions);
  }

  @override
  void didUpdateWidget(PageActionButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      JarvisControls.of(oldWidget.client).unbind(this);
      JarvisControls.of(widget.client).bind(this, _actions);
    }
  }

  @override
  void dispose() {
    JarvisControls.of(widget.client).unbind(this);
    super.dispose();
  }

  Iterable<PageAction> _actions() sync* {
    final press = widget.onPressed;
    if (!mounted ||
        press == null ||
        ModalRoute.of(context)?.isCurrent != true ||
        !TickerMode.of(context) ||
        (Scaffold.maybeOf(context)?.isDrawerOpen ?? false))
      return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty)
      return;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    if (!(Offset.zero & MediaQuery.sizeOf(context)).contains(center)) return;
    yield PageAction(widget.tooltip, () {
      final response = widget.response;
      press();
      return response;
    }, aliases: widget.aliases);
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: widget.tooltip,
    icon: widget.icon,
    onPressed: widget.onPressed,
  );
}
