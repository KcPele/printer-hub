// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversion_created.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ConversionCreated _$ConversionCreatedFromJson(Map<String, dynamic> json) =>
    ConversionCreated(
      createdAt: DateTime.parse(json['created_at'] as String),
      errorCode: json['error_code'] as String?,
      fileName: json['file_name'] as String,
      id: json['id'] as String,
      mimeType: json['mime_type'] as String,
      sizeBytes: (json['size_bytes'] as num).toInt(),
      status: ConversionStatus.fromJson(json['status'] as String),
      upload: UploadInstructions.fromJson(
        json['upload'] as Map<String, dynamic>,
      ),
    );

Map<String, dynamic> _$ConversionCreatedToJson(ConversionCreated instance) =>
    <String, dynamic>{
      'created_at': instance.createdAt.toIso8601String(),
      'error_code': ?instance.errorCode,
      'file_name': instance.fileName,
      'id': instance.id,
      'mime_type': instance.mimeType,
      'size_bytes': instance.sizeBytes,
      'status': instance.status.toJson(),
      'upload': instance.upload.toJson(),
    };
