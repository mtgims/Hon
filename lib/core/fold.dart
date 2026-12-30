const _letters = [
  'aáàäâãåāăąǎảạấầẩẫậắằẳẵặ', 'cçćčĉċ', 'dďđ', 'eéèëêēĕėęěẽẻẹếềểễệ', 'gğĝġģ', 'hĥħ', 'iíìïîĩīĭįıǐỉị', 'jĵ', 'kķ', 'lĺļľł', 'nñńņň',
  'oóòöôõøōŏőǒơỏọốồổỗộớờởỡợ', 'rŕŗř', 'sśŝşšș', 'tţťŧț', 'uúùüûũūŭůűųǔưủụứừửữự', 'wŵ', 'yýÿŷỳỵỷỹ', 'zźżž',
];
final _plain = {
  for (final l in _letters)
    for (final c in l.codeUnits.skip(1)) c: l[0],
  for (final (c, to) in const [('ß', 'ss'), ('æ', 'ae'), ('œ', 'oe')]) c.codeUnitAt(0): to,
};
final _ascii = RegExp(r'^[\x00-\x7F]*$');

/// [s] as searches and titles are compared: lower case, Latin letters without their accents, and
/// full-width letters as plain ones. "Página" → "pagina".
String fold(String s) {
  final low = s.toLowerCase();
  if (_ascii.hasMatch(low)) return low;
  final out = StringBuffer();
  var latin = false;
  for (final c in low.codeUnits) {
    // An accent apart from its letter, as macOS writes file names. After any other script it's
    // part of the letter: и and й are two.
    if (latin && c >= 0x300 && c <= 0x36F) continue;
    final to = c >= 0xFF01 && c <= 0xFF5E ? String.fromCharCode(c - 0xFEE0).toLowerCase() : c == 0x3000 ? ' ' : _plain[c];
    to == null ? out.writeCharCode(c) : out.write(to);
    latin = to != null || c < 0x80;
  }
  return out.toString();
}
