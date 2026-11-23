// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

import 'conversion_status.dart';
import 'upload_instructions.dart';

part 'conversion_created.g.dart';

@JsonSerializable()
class ConversionCreated {
  const ConversionCreated({
    required this.createdAt,
    required this.errorCode,
    required this.fileName,
    required this.id,
    required this.mimeType,
    required this.sizeBytes,
    required this.status,
    required this.upload,
  });

  factory ConversionCreated.fromJson(Map<String, Object?> json) =>
      _$ConversionCreatedFromJson(json);

  @JsonKey(name: 'created_at')
  final DateTime createdAt;
  @JsonKey(name: 'error_code')
  final String? errorCode;
  @JsonKey(name: 'file_name')
  final String fileName;
  final String id;
  @JsonKey(name: 'mime_type')
  final String mimeType;
  @JsonKey(name: 'size_bytes')
  final int sizeBytes;
  final ConversionStatus status;
  final UploadInstructions upload;

  Map<String, Object?> toJson() => _$ConversionCreatedToJson(this);
}
