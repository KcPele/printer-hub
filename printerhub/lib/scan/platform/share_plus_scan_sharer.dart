// Talks to the phone's share sheet and its "Save as" screen through
// plugins, which only run on a device. `FakeScanSharer` stands in for it in
// tests.
// coverage:ignore-file
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:printerhub/scan/scan_output.dart';
import 'package:share_plus/share_plus.dart';

/// Shares files through the phone's own share sheet, and saves a copy
/// through its own "Save as" screen.
class SharePlusScanSharer implements ScanSharer {
  const new();

  @override
  Future<void> share(List<File> files, {required String name}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [for (final file in files) XFile(file.path)],
        subject: name,
      ),
    );
  }

  @override
  Future<bool> save(
    File file, {
    required String name,
    required String mimeType,
  }) async {
    final saved = await FilePicker.saveFile(
      fileName: name,
      bytes: await file.readAsBytes(),
      mimeType: mimeType,
    );
    return saved != null;
  }
}
