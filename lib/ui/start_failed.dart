import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/l10n.dart';
import 'tokens.dart' show Gaps;

/// Shown when Hon couldn't start. It uses nothing that is read at the start, as any of it may be
/// what failed: no settings, no theme of Hon's, no [app].
class StartFailed extends StatefulWidget {
  const StartFailed({super.key, required this.error, required this.details, required this.again, this.folder});
  final Object error;

  /// For whoever looks into it.
  final String details;

  /// Starts Hon anew; it draws over this page, or draws it again.
  final Future<void> Function() again;

  /// Where Hon keeps its data, on computers.
  final String? folder;

  @override
  State<StartFailed> createState() => _StartFailedState();
}

class _StartFailedState extends State<StartFailed> {
  var _trying = false;

  @override
  void didUpdateWidget(StartFailed old) {
    super.didUpdateWidget(old);
    _trying = false;
  }

  void _again() {
    setState(() => _trying = true);
    widget.again();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Hon',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(),
        darkTheme: ThemeData.dark(),
        home: Builder(builder: (context) {
          final text = Theme.of(context).textTheme;
          return Scaffold(
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.error_outline, size: 48, color: Theme.of(context).colorScheme.outline),
                      const SizedBox(height: 16),
                      Text(tr("Hon couldn't start"), style: text.titleLarge, textAlign: TextAlign.center),
                      const SizedBox(height: Gaps.min),
                      SelectableText(_reason(widget.error), style: text.bodyMedium, textAlign: TextAlign.center),
                      const SizedBox(height: 24),
                      Wrap(alignment: WrapAlignment.center, spacing: Gaps.min, runSpacing: Gaps.min, children: [
                        FilledButton(onPressed: _trying ? null : _again, child: Text(tr('Try again'))),
                        if (widget.folder case final dir?)
                          OutlinedButton(onPressed: () => launchUrl(Uri.directory(dir)), child: Text(tr('Open data folder'))),
                        OutlinedButton(onPressed: () => Clipboard.setData(ClipboardData(text: widget.details)), child: Text(tr('Copy details'))),
                      ]),
                    ]),
                  ),
                ),
              ),
            ),
          );
        }),
      );
}

String _reason(Object e) => switch (e) {
      FileSystemException(:final path?, :final osError) when path.isNotEmpty => '${osError?.message ?? e.message}\n$path',
      _ => '$e',
    };
