import 'package:flutter/material.dart';

/// Straight red lap flag on a dark pole with the lap number centred on the
/// cloth — the same on the map and in the data line.
class LapFlag extends StatelessWidget {
  final int number;
  final double size;
  const LapFlag(this.number, {super.key, this.size = 24});

  @override
  Widget build(BuildContext context) {
    final k = size / 24;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(children: [
        Positioned(
          left: 4 * k,
          top: 2 * k,
          bottom: 1 * k,
          child: Container(width: 2 * k, color: const Color(0xFF37474F)),
        ),
        Positioned(
          left: 6 * k,
          top: 2 * k,
          width: 15 * k,
          height: 11 * k,
          child: Container(
            color: const Color(0xFFE53935),
            alignment: Alignment.center,
            child: Text('$number',
                style: TextStyle(
                    fontSize: 8.5 * k, height: 1, color: Colors.white, fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    );
  }
}
