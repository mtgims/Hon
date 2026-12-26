import '../ui_audit_test.dart' show tourSections;
import 'sweep.dart';

// One file per layout and part, so they run side by side.
void main() => sweep('desktop-1400', 'sections', tourSections);
