import 'package:flutter/material.dart';

/// A page of a TabBarView that stays in memory while another one is shown: built once, and
/// swiping back to it is smooth.
class KeepTab extends StatefulWidget {
  final Widget child;
  const KeepTab({super.key, required this.child});
  @override
  State<KeepTab> createState() => _KeepTabState();
}

class _KeepTabState extends State<KeepTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
