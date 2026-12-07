import 'package:flutter/foundation.dart';

/// Tiny RU/EN switch.
class Lang {
  static final en = ValueNotifier<bool>(false);
}

String tr(String ru, String en) => Lang.en.value ? en : ru;
