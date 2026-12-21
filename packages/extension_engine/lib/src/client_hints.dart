/// The `Sec-CH-UA` headers a Chromium browser with [userAgent] sends over HTTPS, or none when
/// it isn't one. Sites that check browsers compare them with the User-Agent, and a pass earned
/// in a web view is tied to what that web view sent.
///
/// The brand list is Chromium's: its decoy brand and the order are picked by the major version
/// (`GenerateBrandVersionList` and `GetGreasedUserAgentBrandVersion` in Chromium's
/// components/embedder_support/user_agent_utils.cc).
Map<String, String> clientHints(String userAgent) {
  final chrome = RegExp(r'Chrome/(\d+)\.').firstMatch(userAgent);
  if (chrome == null) return const {};
  final major = int.parse(chrome[1]!);
  final edge = RegExp(r'Edg[A]?/(\d+)\.').firstMatch(userAgent);
  final brand = edge != null
      ? 'Microsoft Edge'
      : userAgent.contains('; wv)')
          ? 'Android WebView'
          : 'Google Chrome';
  const chars = [' ', '(', ':', '-', '.', '/', ')', ';', '=', '?', '_'];
  const versions = ['8', '99', '24'];
  const orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]];
  final order = orders[major % orders.length];
  final list = List.filled(3, '');
  list[order[0]] = '"Not${chars[major % chars.length]}A${chars[(major + 1) % chars.length]}Brand";v="${versions[major % versions.length]}"';
  list[order[1]] = '"Chromium";v="$major"';
  list[order[2]] = '"$brand";v="${edge?[1] ?? major}"';
  final platform = switch (userAgent) {
    _ when userAgent.contains('Android') => 'Android',
    _ when userAgent.contains('Windows') => 'Windows',
    _ when userAgent.contains('Mac OS X') => 'macOS',
    _ when userAgent.contains('CrOS') => 'Chrome OS',
    _ when userAgent.contains('Linux') => 'Linux',
    _ => '',
  };
  return {
    'sec-ch-ua': list.join(', '),
    'sec-ch-ua-mobile': userAgent.contains('Mobile') ? '?1' : '?0',
    if (platform.isNotEmpty) 'sec-ch-ua-platform': '"$platform"',
  };
}

/// [headers] with [clientHints] for their User-Agent added, over HTTPS only (as browsers do)
/// and only where the caller set none of its own.
Map<String, String> withClientHints(Uri uri, Map<String, String> headers) {
  if (!uri.isScheme('https') || headers.keys.any((k) => k.startsWith('sec-ch-ua'))) return headers;
  final hints = clientHints(headers['user-agent'] ?? '');
  return hints.isEmpty ? headers : {...headers, ...hints};
}
