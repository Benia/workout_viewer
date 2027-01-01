import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:workout_viewer/widgets/map3d.dart';
import 'package:workout_viewer/widgets/workout_chart.dart';

void main() {
  testWidgets('the 3D map talks with its page', (t) async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final said = <String>[];
    final ids = <int>[];
    m.setMockMethodCallHandler(SystemChannels.platform_views, (c) async {
      if (c.method == 'create') {
        final id = (c.arguments as Map)['id'] as int;
        ids.add(id);
        m.setMockMethodCallHandler(MethodChannel('runkee/map3d/$id'), (c) async => said.add(c.arguments as String));
        return 1;
      }
      if (c.method == 'resize') return <Object?, Object?>{'width': 300.0, 'height': 200.0};
      return null;
    });
    final pose = ValueNotifier<Map3DPose?>(null);
    const track = Map3DTrack([0, 10, 20], [47.0, 47.001, 47.002], [28.0, 28.0, 28.0], null);
    LatLng? tap;
    List<(double, double)>? seen;
    var fails = 0;
    Widget map({double ct = 5, int go = 0, bool dark = false}) => Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 2.75),
            child: Center(
              child: SizedBox(
                width: 300,
                height: 200,
                child: Map3D(
                  dark: dark,
                  track: track,
                  look: const Map3DLook((2.5, Colors.blue), (6.5, Colors.white), (5, null)),
                  t0: 0,
                  t1: 20,
                  cursorT: ct,
                  marks: const <ViewRange>[],
                  flags: const [],
                  go: go,
                  pose: pose,
                  onTap: (p) => tap = p,
                  onHold: (_) {},
                  onHoldMove: (_) {},
                  onHoldEnd: () {},
                  onMoved: () {},
                  onSeen: (r) => seen = r,
                  onFail: () => fails++,
                ),
              ),
            ),
          ),
        );
    Future<void> say(Map<String, Object?> o) => m.handlePlatformMessage('runkee/map3d/${ids.last}',
        const StandardMethodCodec().encodeMethodCall(MethodCall('say', jsonEncode(o))), (_) {});

    await t.pumpWidget(map());
    await t.pump();
    await t.pump();
    expect(ids, hasLength(1));
    await say({'e': 'page'});
    await t.pump();
    final start = said.single;
    expect(start, startsWith('R.start('));
    final j = jsonDecode(start.substring(8, start.length - 1)) as Map;
    expect(j['ratio'], 2.0);
    expect(j['track']['t'], [0, 10, 20]);
    expect(j['at']['ct'], 5);
    expect(j['look']['bold'], [0, 0, 0, -1]);

    await say({'e': 'ready'});
    await say({'e': 'run', 'x': 150, 'y': 100.5, 'b': -32, 'p': 55});
    expect(pose.value!.at, const Offset(150, 100.5));
    expect(pose.value!.bearing, -32);
    await say({'e': 'tap', 'lo': 28, 'la': 47.001});
    expect(tap, const LatLng(47.001, 28));
    await say({
      'e': 'seen',
      'r': [
        [1, 7.5]
      ]
    });
    expect(seen, [(1.0, 7.5)]);

    await t.pumpWidget(map(ct: 6, go: 3));
    expect(said.last, startsWith('R.set('));
    expect(said.last, endsWith(',3)'));

    // another theme: a new window, the same track
    await t.pumpWidget(map(ct: 6, dark: true));
    await t.pump();
    await t.pump();
    expect(ids, hasLength(2));
    // the server does not answer
    await t.pump(const Duration(seconds: 16));
    expect(fails, 1);
    await say({'e': 'fail', 'm': 'x'});
    expect(fails, 2);
    await t.pumpWidget(const SizedBox());
  });
}
