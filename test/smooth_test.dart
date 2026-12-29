import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/widgets/keep_tab.dart';

class _Count extends StatefulWidget {
  final VoidCallback made;
  const _Count(this.made);
  @override
  State<_Count> createState() => _CountState();
}

class _CountState extends State<_Count> {
  @override
  void initState() {
    super.initState();
    widget.made();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  testWidgets('a tab is made once, however often it is left', (t) async {
    var made = 0;
    await t.pumpWidget(MaterialApp(
        home: DefaultTabController(
            length: 3,
            child: Column(children: [
              const TabBar(tabs: [Tab(text: 'a'), Tab(text: 'b'), Tab(text: 'c')]),
              Expanded(
                  child: TabBarView(children: [
                const SizedBox(),
                const SizedBox(),
                KeepTab(child: _Count(() => made++)),
              ])),
            ]))));
    for (final x in ['c', 'a', 'c', 'b', 'a', 'c']) {
      await t.tap(find.text(x));
      await t.pumpAndSettle();
    }
    expect(made, 1);
  });
}
