// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversion_detail.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ConversionDetail _$ConversionDetailFromJson(Map<String, dynamic> json) =>
    ConversionDetail(
      createdAt: DateTime.parse(json['created_at'] as String),
      downloadExpiresAt: json['download_expires_at'] == null
          ? null
          : DateTime.parse(json['download_expires_at'] as String),
      downloadUrl: json['download_url'] as String?,
      errorCode: json['error_code'] as String?,
      fileName: json['file_name'] as String,
      id: json['id'] as String,
      mimeType: json['mime_type'] as String,
      sizeBytes: (json['size_bytes'] as num).toInt(),
      status: ConversionStatus.fromJson(json['status'] as String),
    );

Map<String, dynamic> _$ConversionDetailToJson(ConversionDetail instance) =>
    <String, dynamic>{
      'created_at': instance.createdAt.toIso8601String(),
      'download_expires_at': ?instance.downloadExpiresAt?.toIso8601String(),
      'download_url': ?instance.downloadUrl,
      'error_code': ?instance.errorCode,
      'file_name': instance.fileName,
      'id': instance.id,
      'mime_type': instance.mimeType,
      'size_bytes': instance.sizeBytes,
      'status': instance.status.toJson(),
    };
