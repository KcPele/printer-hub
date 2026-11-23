// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, unused_import, invalid_annotation_target, unnecessary_import

import 'package:json_annotation/json_annotation.dart';

part 'conversion_create.g.dart';

@JsonSerializable()
class ConversionCreate {
  const ConversionCreate({
    required this.fileName,
    required this.mimeType,
    required this.sizeBytes,
  });

  factory ConversionCreate.fromJson(Map<String, Object?> json) =>
      _$ConversionCreateFromJson(json);

  @JsonKey(name: 'file_name')
  final String fileName;
  @JsonKey(name: 'mime_type')
  final String mimeType;
  @JsonKey(name: 'size_bytes')
  final int sizeBytes;

  Map<String, Object?> toJson() => _$ConversionCreateToJson(this);
}
