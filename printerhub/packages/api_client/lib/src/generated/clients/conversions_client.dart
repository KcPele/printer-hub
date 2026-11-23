// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unused_import, invalid_annotation_target, unnecessary_import

import 'package:dio/dio.dart';
import 'package:retrofit/retrofit.dart';

import '../models/conversion_create.dart';
import '../models/conversion_created.dart';
import '../models/conversion_detail.dart';
import '../models/conversion_read.dart';

part 'conversions_client.g.dart';

@RestApi()
abstract class ConversionsClient {
  factory ConversionsClient(Dio dio, {String? baseUrl}) = _ConversionsClient;

  /// Create Conversion.
  ///
  /// Register an Office file to convert to PDF.
  ///
  /// Send the bytes to the upload URL, then call `start`.
  @POST('/api/v1/organizations/{org_id}/conversions')
  Future<ConversionCreated> createConversion({
    @Path('org_id') required String orgId,
    @Body() required ConversionCreate body,
    @Header('Idempotency-Key') String? idempotencyKey,
  });

  /// Get Conversion.
  ///
  /// Where the conversion stands; once done, a short-lived link to the PDF.
  @GET('/api/v1/organizations/{org_id}/conversions/{conversion_id}')
  Future<ConversionDetail> getConversion({
    @Path('conversion_id') required String conversionId,
    @Path('org_id') required String orgId,
  });

  /// Start Conversion.
  ///
  /// Queue the conversion once the file is uploaded. Starting twice is harmless.
  @POST('/api/v1/organizations/{org_id}/conversions/{conversion_id}/start')
  Future<ConversionRead> startConversion({
    @Path('conversion_id') required String conversionId,
    @Path('org_id') required String orgId,
  });
}
