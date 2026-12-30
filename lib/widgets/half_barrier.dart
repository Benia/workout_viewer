import 'package:flutter/material.dart';

/// A bottom sheet of a fixed height whose shade is painted only where it shows, above the sheet;
/// while the sheet is on its way it is painted whole. Under the sheet it only cost time.
class FixedSheetRoute<T> extends ModalBottomSheetRoute<T> {
  final double height;
  FixedSheetRoute({
    required this.height,
    required super.builder,
    required BuildContext context,
    super.backgroundColor,
    super.sheetAnimationStyle,
  }) : super(
          capturedThemes: InheritedTheme.capture(from: context, to: Navigator.of(context).context),
          barrierLabel: MaterialLocalizations.of(context).scrimLabel,
          barrierOnTapHint:
              MaterialLocalizations.of(context).scrimOnTapHint(MaterialLocalizations.of(context).bottomSheetLabel),
          modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
          isScrollControlled: true,
          showDragHandle: true,
          useSafeArea: true,
          constraints: BoxConstraints(maxHeight: height, minHeight: height, maxWidth: double.infinity),
        );

  @override
  Widget buildModalBarrier() => ClipRect(clipper: _Above(animation!, height), child: super.buildModalBarrier());
}

class _Above extends CustomClipper<Rect> {
  final Animation<double> way;
  final double height;
  _Above(this.way, this.height) : super(reclip: way);

  // 40: the rounded corners of the sheet
  @override
  Rect getClip(Size size) => way.value < 1 || size.height <= height
      ? Offset.zero & size
      : Rect.fromLTRB(0, 0, size.width, size.height - height + 40);

  @override
  bool shouldReclip(_Above old) => old.way != way || old.height != height;
}
