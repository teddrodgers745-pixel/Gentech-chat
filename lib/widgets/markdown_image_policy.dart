import 'package:flutter/material.dart';

/// L52: политика картинок в markdown от модели.
/// Локальный файл открывается только из папок, зарегистрированных
/// приложением (Documents/GenTech/...), а не по любому file:// пути,
/// который модель могла выдумать. Внешняя картинка не грузится молча:
/// сначала заглушка с доменом, загрузка — только по нажатию.
bool isRegisteredLocalImagePath(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.contains('/GenTech/images/') ||
      normalized.contains('/GenTech/files/') ||
      normalized.contains('/GenTech/artifacts/');
}

bool isExternalImageUri(Uri uri) =>
    uri.scheme == 'http' || uri.scheme == 'https';

/// Заглушка внешней картинки: домен виден, загрузка по нажатию.
class ExternalImageConsent extends StatelessWidget {
  final Uri uri;
  final String alt;
  final Color muted;
  final VoidCallback onLoad;

  const ExternalImageConsent({
    super.key,
    required this.uri,
    required this.alt,
    required this.muted,
    required this.onLoad,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            alt.isEmpty ? 'Внешнее изображение' : alt,
            textAlign: TextAlign.center,
            style: TextStyle(color: muted, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(
            uri.host,
            textAlign: TextAlign.center,
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey('external_image_load'),
            onPressed: onLoad,
            child: const Text('Загрузить'),
          ),
        ],
      ),
    );
  }
}
