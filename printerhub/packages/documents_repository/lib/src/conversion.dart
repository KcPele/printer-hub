import 'dart:io';

/// Where a conversion to PDF stands, as `DocumentsRepository.convertToPdf`
/// reports it.
sealed class ConversionProgress {
  const new();
}

/// The file is on its way to the workspace's storage.
class ConversionSending extends ConversionProgress {
  const new();
}

/// The file arrived, and the workspace is converting it.
class ConversionWorking extends ConversionProgress {
  const new();
}

/// The PDF is on the phone, at [pdf].
class ConversionDone extends ConversionProgress {
  const new(this.pdf);

  final File pdf;
}

/// The conversion did not finish. [code] is the API's stable error code
/// (`conversion.too_large`, `conversion.password_protected`, ...), or
/// `conversion.transfer` when a file could not be moved, or
/// `conversion.unreachable` when the API could not be reached.
class ConversionFailed extends ConversionProgress {
  const new(this.code);

  final String code;
}
