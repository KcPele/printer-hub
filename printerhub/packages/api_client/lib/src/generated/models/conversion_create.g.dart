// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversion_create.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ConversionCreate _$ConversionCreateFromJson(Map<String, dynamic> json) =>
    ConversionCreate(
      fileName: json['file_name'] as String,
      mimeType: json['mime_type'] as String,
      sizeBytes: (json['size_bytes'] as num).toInt(),
    );

Map<String, dynamic> _$ConversionCreateToJson(ConversionCreate instance) =>
    <String, dynamic>{
      'file_name': instance.fileName,
      'mime_type': instance.mimeType,
      'size_bytes': instance.sizeBytes,
    };
