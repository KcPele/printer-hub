// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

import 'conversion_status.dart';

part 'conversion_read.g.dart';

@JsonSerializable()
class ConversionRead {
  const ConversionRead({
    required this.createdAt,
    required this.errorCode,
    required this.fileName,
    required this.id,
    required this.mimeType,
    required this.sizeBytes,
    required this.status,
  });

  factory ConversionRead.fromJson(Map<String, Object?> json) =>
      _$ConversionReadFromJson(json);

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

  Map<String, Object?> toJson() => _$ConversionReadToJson(this);
}
