/// Which build this is: 'lab' (personal Runkee Lab) or 'play' (Google Play).
/// Set with --dart-define=FLAVOR=... by the workflow; code behind
/// `if (isLab)` is left out of the Play build entirely.
const String flavor = String.fromEnvironment('FLAVOR', defaultValue: 'lab');
const bool isLab = flavor != 'play';
const String appTitle = isLab ? 'Runkee Lab' : 'Runkee';
