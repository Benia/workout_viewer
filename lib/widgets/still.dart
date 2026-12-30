import 'package:flutter/widgets.dart';

/// A part that is the same from frame to frame: made anew only when [sign] (everything its look
/// depends on) changes, however often the screen around is built.
class Still extends StatefulWidget {
  final Object sign;
  final Widget Function() make;
  const Still(this.sign, this.make, {super.key});
  @override
  State<Still> createState() => _StillState();
}

class _StillState extends State<Still> {
  late Widget _made = widget.make();

  @override
  void didUpdateWidget(Still old) {
    super.didUpdateWidget(old);
    if (old.sign != widget.sign) _made = widget.make();
  }

  @override
  Widget build(BuildContext context) => _made;
}
