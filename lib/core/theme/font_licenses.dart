import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Enregistre les licences OFL des polices embarquées dans Juamea.
void registerFontLicenses() => LicenseRegistry.addLicense(() async* {
  for (final MapEntry(key: font, value: file) in const {
    'Figtree': 'OFL-Figtree.txt',
    'JetBrains Mono': 'OFL-JetBrainsMono.txt',
    'Urbanist': 'OFL-Urbanist.txt',
  }.entries) {
    yield LicenseEntryWithLineBreaks(
      [font],
      await rootBundle.loadString('assets/fonts/licenses/$file'),
    );
  }
});
