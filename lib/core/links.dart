/// Links Hon opens from outside: `hon://add-repo?url=<the repo's address>`, from an "Add to Hon"
/// button on a repo's web page.
library;

/// The repo a link asks to add, or null when it isn't such a link. Only HTTPS repos: a web page
/// must not point Hon at a file or a server on this device.
Uri? repoFromLink(String link) {
  final u = Uri.tryParse(link.trim());
  if (u == null || !u.isScheme('hon') || u.host != 'add-repo') return null;
  final repo = Uri.tryParse(u.queryParameters['url'] ?? '');
  return repo != null && repo.isScheme('https') && repo.host.isNotEmpty ? repo : null;
}

/// The links among a desktop program's arguments (Linux and Windows pass the link that way).
List<String> linksIn(List<String> args) => [for (final a in args) if (a.toLowerCase().startsWith('hon:')) a];

/// The family the Linux runner found for the desktop's interface font, if it passed one.
String? desktopFontIn(List<String> args) =>
    [for (final a in args) if (a.startsWith('--hon-ui-font=') && a.length > 14) a.substring(14)].firstOrNull;
