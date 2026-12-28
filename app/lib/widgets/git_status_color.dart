import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

// supportWarning is a fill colour: as text on a light layer it is about 1.6:1.
// Yellow 60 clears AA there.
const Color _modifiedOnLight = Color(0xFF8E6A00);

// supportSuccess is 3.35:1 on White; Green 60 clears AA.
const Color _addedOnLight = Color(0xFF198038);

bool _isLight(CarbonColors colors) => colors.background.computeLuminance() > 0.5;

/// What a git status letter is called, for a screen reader and for wherever the
/// letter alone would not be understood.
String gitStatusWord(String status) => switch (status) {
  'M' => 'modified',
  'A' => 'added',
  'D' => 'deleted',
  'R' => 'renamed',
  'C' => 'copied',
  'T' => 'type changed',
  'U' => 'untracked',
  '!' => 'conflict',
  _ => status,
};

/// Maps a git status letter (M/A/D/R/U/!) to its Carbon role colour.
///
/// Shared by the Git panel's file rows and the diff viewer's header badge so
/// the whole letter vocabulary is answered in one place: a surface that
/// renders a status letter must take its colour from here, not invent a
/// second mapping.
Color gitStatusColor(CarbonColors colors, String status) {
  return switch (status) {
    'M' => _isLight(colors) ? _modifiedOnLight : colors.supportWarning,
    'A' => _isLight(colors) ? _addedOnLight : colors.supportSuccess,
    'D' => colors.supportError,
    'R' => colors.supportInfo,
    'U' => _isLight(colors) ? _addedOnLight : colors.supportSuccess,
    '!' => colors.supportCautionMajor,
    _ => colors.iconSecondary,
  };
}
