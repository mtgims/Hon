import 'dart:ui' show Locale, PlatformDispatcher;

import 'l10n.dart';

/// The closest of [languages] to the system's.
String systemLanguage([Locale? l]) {
  final at = l ?? PlatformDispatcher.instance.locale;
  if (at.languageCode != 'es') return 'en';
  return at.countryCode == 'ES' ? 'es-ES' : 'es-419';
}

Locale get locale => switch (language) {
      'es-419' => const Locale('es', '419'),
      'es-ES' => const Locale('es', 'ES'),
      _ => const Locale('en'),
    };
