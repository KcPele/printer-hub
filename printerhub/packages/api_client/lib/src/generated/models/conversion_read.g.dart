// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversion_read.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ConversionRead _$ConversionReadFromJson(Map<String, dynamic> json) =>
    ConversionRead(
      createdAt: DateTime.parse(json['created_at'] as String),
      errorCode: json['error_code'] as String?,
      fileName: json['file_name'] as String,
      id: json['id'] as String,
      mimeType: json['mime_type'] as String,
      sizeBytes: (json['size_bytes'] as num).toInt(),
      status: ConversionStatus.fromJson(json['status'] as String),
    );

Map<String, dynamic> _$ConversionReadToJson(ConversionRead instance) =>
    <String, dynamic>{
      'created_at': instance.createdAt.toIso8601String(),
      'error_code': ?instance.errorCode,
      'file_name': instance.fileName,
      'id': instance.id,
      'mime_type': instance.mimeType,
      'size_bytes': instance.sizeBytes,
      'status': instance.status.toJson(),
    };
