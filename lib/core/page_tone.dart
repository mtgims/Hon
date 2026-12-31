/// What a page's pixels go through on their way to the screen, as a color matrix (4 rows of 5);
/// null when they stay as they are. [tone] is one of `reader.tone`; [dim] and [warm] go from 0 to 1.
List<double>? toneMatrix({String tone = 'original', double dim = 0, double warm = 0}) {
  if (tone == 'original' && dim == 0 && warm == 0) return null;
  // Warm light has less green and far less blue.
  final light = [1 - dim, (1 - dim) * (1 - .25 * warm), (1 - dim) * (1 - .65 * warm)];
  const gray = [.2126, .7152, .0722];
  return [
    for (var row = 0; row < 3; row++) ...[
      for (var from = 0; from < 3; from++)
        light[row] * switch (tone) { 'gray' => gray[from], 'inverted' => from == row ? -1 : 0, _ => from == row ? 1 : 0 },
      0,
      tone == 'inverted' ? 255 * light[row] : 0,
    ],
    0, 0, 0, 1, 0,
  ];
}
