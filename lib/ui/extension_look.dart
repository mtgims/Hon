import 'package:material_ui/material_ui.dart';

import '../extensions/protocol.dart';
import 'desktop.dart';

/// An extension's icon, or a plain puzzle piece when it has none.
class ExtensionIcon extends StatelessWidget {
  final Map<String, Object?> manifest;
  final double size;
  const ExtensionIcon(this.manifest, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), bytes = iconBytes(manifest['icon']), radius = BorderRadius.circular(size * .22);
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: radius, color: bytes == null ? p.raised : null),
      foregroundDecoration: BoxDecoration(borderRadius: radius, border: Border.all(color: p.border, width: .5)),
      child: bytes != null
          ? Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, filterQuality: FilterQuality.medium, gaplessPlayback: true)
          : Icon(Icons.extension_outlined, size: size * .5, color: p.muted),
    );
  }
}
