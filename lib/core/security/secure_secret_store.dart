// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/foundation.dart';
import 'package:gentech_downloads/gentech_downloads.dart';

/// L49-A: защищённое хранение секретов (Android Keystore через
/// локальный плагин gentech_downloads).
///
/// Контракт:
///  * секрет НИКОГДА не пишется в plain SharedPreferences этим слоем;
///  * запись считается успешной только после обратного чтения и
///    точного совпадения значения ([writeVerified]);
///  * миграция legacy-значения всегда удаляет старое plain-значение
///    ([migrateLegacy]): FlutterSharedPreferences.xml теперь попадает
///    в Android Backup (чаты и настройки восстанавливаются, L50),
///    поэтому plain-секрет не должен оставаться в нём ни при каком
///    исходе записи в Keystore;
///  * обращение к каналу ограничено таймаутом: зависший плагин не
///    вешает старт приложения и очередь persist настроек;
///  * если Keystore недоступен (не Android, тесты без канала, сбой),
///    значение живёт только в памяти процесса ([_memory]) — приложение
///    продолжает работать в текущем запуске, но секрет не утекает
///    в plain-хранилище и не переживает перезапуск: после перезапуска
///    подключение делается заново, как после восстановления backup.
abstract interface class SecretBackend {
  Future<String?> read(String name);
  Future<bool> write(String name, String value);
  Future<bool> delete(String name);
}

/// Бэкенд Android Keystore через плагин gentech_downloads.
class KeystoreSecretBackend implements SecretBackend {
  const KeystoreSecretBackend();

  @override
  Future<String?> read(String name) => GentechSecureSecrets.read(name);

  @override
  Future<bool> write(String name, String value) =>
      GentechSecureSecrets.write(name, value);

  @override
  Future<bool> delete(String name) => GentechSecureSecrets.delete(name);
}

/// Имена секретов. Один секрет — одно имя; коллекции (пресеты,
/// инструменты, MCP, задачи) хранят секрет каждой сущности отдельно,
/// чтобы удаление сущности удаляло и её секрет.
abstract final class SecretNames {
  static const String settingsApiKey = 'settings.apiKey';
  static const String customSearchApiKey = 'settings.customSearchApiKey';
  static const String polzaToken = 'auth.polza.token';
  static const String routerAiToken = 'auth.routerai.token';
  static const String providerApiKey = 'provider.apiKey';

  static String presetApiKey(String id) => 'preset.$id.apiKey';
  static String toolSecrets(String id) => 'tool.$id.secrets';
  static String mcpToken(String id) => 'mcp.$id.token';
  static String jobApiKey(String jobId) => 'job.$jobId.apiKey';
}

class SecureSecretStore {
  SecureSecretStore._();

  static final SecureSecretStore instance = SecureSecretStore._();

  SecretBackend _backend = const KeystoreSecretBackend();

  /// Память процесса: зеркало подтверждённых значений и единственное
  /// место секрета, пока Keystore недоступен. Не персистится.
  final Map<String, String> _memory = <String, String>{};

  /// true после первого успешного обращения к Keystore в процессе.
  bool _backendAlive = false;

  bool get backendAlive => _backendAlive;

  /// Потолок одного обращения к Keystore. На устройстве канал
  /// отвечает мгновенно; таймаут — только страховка от зависшего
  /// плагина (heal L49: без него settings.load()/persist ждали
  /// канал бесконечно).
  static const Duration _backendTimeout = Duration(seconds: 5);

  Future<String?> _readBackend(String name) =>
      _backend.read(name).timeout(_backendTimeout);

  @visibleForTesting
  void debugSetBackend(SecretBackend? backend) {
    _backend = backend ?? const KeystoreSecretBackend();
    _backendAlive = false;
  }

  @visibleForTesting
  void debugClearMemory() => _memory.clear();

  /// Читает секрет: Keystore, при его недоступности — память процесса.
  /// null — секрета нет (или он недоступен в этом процессе).
  Future<String?> read(String name) async {
    try {
      final value = await _readBackend(name);
      _backendAlive = true;
      if (value != null) {
        _memory[name] = value;
        return value;
      }
      // Keystore ответил «нет», но в памяти есть значение, чья запись
      // ранее не подтвердилась: оно живо до конца процесса.
      return _memory[name];
    } catch (_) {
      return _memory[name];
    }
  }

  /// Пишет секрет и проверяет обратным чтением. true — значение
  /// подтверждённо лежит в Keystore. При false значение остаётся
  /// только в памяти процесса; вызывающий НЕ должен писать его
  /// в plain-хранилище как фолбэк.
  Future<bool> writeVerified(String name, String value) async {
    if (value.isEmpty) return delete(name);
    _memory[name] = value;
    try {
      final ok =
          await _backend.write(name, value).timeout(_backendTimeout);
      if (!ok) return false;
      final back = await _readBackend(name);
      _backendAlive = true;
      return back == value;
    } catch (_) {
      return false;
    }
  }

  /// Удаляет секрет из Keystore и памяти. true — Keystore подтвердил
  /// отсутствие значения.
  Future<bool> delete(String name) async {
    _memory.remove(name);
    try {
      final ok = await _backend.delete(name).timeout(_backendTimeout);
      if (!ok) return false;
      final back = await _readBackend(name);
      _backendAlive = true;
      return back == null || back.isEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Миграция одного legacy-секрета из plain SharedPreferences.
  ///
  /// [legacyValue] — значение из plain-хранилища (null/'' — нет);
  /// [deleteLegacy] — удаление plain-ключа. Вызывается ВСЕГДА (L50):
  /// файл настроек входит в Android Backup, и plain-секрет не должен
  /// уехать в облачную копию, даже если запись в Keystore не
  /// подтвердилась.
  ///
  /// Возвращает действующее значение: legacy (если было — оно источник
  /// миграции и побеждает ранее записанное), иначе значение Keystore,
  /// иначе null. Если Keystore недоступен, значение остаётся только
  /// в памяти процесса до перезапуска.
  Future<String?> migrateLegacy({
    required String name,
    required String? legacyValue,
    required Future<void> Function() deleteLegacy,
  }) async {
    final legacy = legacyValue ?? '';
    if (legacy.isEmpty) {
      return read(name);
    }
    await writeVerified(name, legacy);
    try {
      await deleteLegacy();
    } catch (_) {
      // Удаление plain-значения не удалось: значение уже в Keystore
      // или памяти процесса; при следующем старте миграция
      // повторится идемпотентно (то же значение перезапишется).
    }
    return legacy;
  }

  /// Удаляет из памяти процесса секреты с префиксом [prefix], чьи
  /// имена не входят в [keepNames]. Используется при загрузке
  /// коллекций: сущность исчезла из plain-списка — её секрет не
  /// должен воскресать из памяти. Keystore-значения удаляются явно
  /// при удалении сущности, здесь трогаем только память.
  void pruneMemory(String prefix, Set<String> keepNames) {
    _memory.removeWhere(
      (name, _) => name.startsWith(prefix) && !keepNames.contains(name),
    );
  }
}

/// Глобальный доступ, как storage/settings в остальном приложении.
final SecureSecretStore secureSecrets = SecureSecretStore.instance;
