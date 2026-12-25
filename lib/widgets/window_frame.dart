import 'package:flutter/material.dart';

/// The thin line round every window (dialogs, menus, sheets from below), so that it stands
/// apart from the screen under it.
BorderSide windowRim(bool dark) => BorderSide(color: dark ? const Color(0xFF7C8087) : const Color(0xFF8D939B));

/// [t] with that line on all its windows; the corners are the usual ones.
ThemeData withWindowRims(ThemeData t) {
  final rim = windowRim(t.brightness == Brightness.dark);
  RoundedRectangleBorder shape(BorderRadius r) => RoundedRectangleBorder(borderRadius: r, side: rim);
  return t.copyWith(
    dialogTheme: DialogThemeData(shape: shape(BorderRadius.circular(28))),
    popupMenuTheme: PopupMenuThemeData(shape: shape(BorderRadius.circular(4))),
    bottomSheetTheme:
        BottomSheetThemeData(shape: shape(const BorderRadius.vertical(top: Radius.circular(28)))),
  );
}
