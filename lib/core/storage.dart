// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat.dart';
import '../models/mcp_server.dart';
import '../models/preset.dart';
import '../models/provider.dart';
import '../models/tool.dart';
import 'history/history_db.dart';
import 'security/secure_secret_store.dart';

/// Plain-хранилище приложения (SharedPreferences).
///
/// L49-A: секреты здесь НЕ живут. Ключи пресетов/провайдера/
/// инструментов, секретные заголовки инструментов и токены MCP
/// хранятся в Android Keystore ([SecureSecretStore]); в plain JSON
/// остаются только несекретные поля (toJson моделей вырезает секреты).
/// Legacy plain-секреты старых версий мигрируют при первом чтении
/// и при стартовом проходе [sweepLegacyPlainSecrets]. L50: файл
/// настроек входит в Android Backup (чаты и настройки
/// восстанавливаются на новом устройстве), поэтому plain-список
/// переписывается без секретов ВСЕГДА, даже если запись в Keystore
/// не подтвердилась: значение тогда живёт только в памяти процесса,
/// а в облачную копию секрет не попадает.
/// P0: защита истории чатов от перезаписи при повреждённом JSON.
///
/// Раньше оба пути чтения ('chats' в ChatStore и [Storage.getChats])
/// при ошибке разбора молча давали пустой/частичный список, а первое
/// же сохранение записывало его поверх исходных данных — история
/// терялась окончательно. Теперь:
///  - строгий разбор идёт в отдельный список: в память попадает
///    только полностью читаемая история;
///  - при ошибке исходная строка копируется в [backupKey], включается
///    режим восстановления ([recoveryNeeded]) и запись истории
///    блокируется ([writeBlocked]) до явного решения пользователя;
///  - читаемые записи повреждённого списка собираются в [salvaged]
///    (частичный JSON: битые записи пропускаются, целые не теряются),
///    но в основную историю попадают только по решению пользователя.
abstract final class ChatHistoryGuard {
  static const String key = 'chats';
  static const String backupKey = 'chats_corrupt_backup';

  static bool recoveryNeeded = false;
  static List<Chat> salvaged = <Chat>[];

  static bool get writeBlocked => recoveryNeeded;

  /// Строгий разбор: ok=true только если читается КАЖДАЯ запись.
  /// При ok=false [salvaged] — те записи, что разобрались по одной.
  static ({bool ok, List<Chat> chats, List<Chat> salvaged}) parse(
    String raw,
  ) {
    if (raw.trim().isEmpty) {
      // Пустая строка данных не несёт — защищать нечего.
      return (ok: true, chats: <Chat>[], salvaged: <Chat>[]);
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return (ok: false, chats: <Chat>[], salvaged: <Chat>[]);
    }
    if (decoded is! List) {
      return (ok: false, chats: <Chat>[], salvaged: <Chat>[]);
    }
    final chats = <Chat>[];
    final salvagedChats = <Chat>[];
    var allOk = true;
    for (final e in decoded) {
      try {
        final chat =
            Chat.fromJson(Map<String, dynamic>.from(e as Map));
        chats.add(chat);
        salvagedChats.add(chat);
      } catch (_) {
        allOk = false;
      }
    }
    if (!allOk) {
      return (ok: false, chats: <Chat>[], salvaged: salvagedChats);
    }
    return (ok: true, chats: chats, salvaged: <Chat>[]);
  }

  static void markOk() {
    recoveryNeeded = false;
    salvaged = <Chat>[];
  }

  /// Включает режим восстановления и сохраняет исходную строку в
  /// резервный ключ. Резервная копия не удаляется после решения
  /// пользователя: это последний снимок повреждённых данных, её
  /// перезапишет только следующее повреждение.
  static Future<void> markCorrupt(
    SharedPreferences prefs,
    String raw,
    List<Chat> salvagedChats,
  ) async {
    recoveryNeeded = true;
    salvaged = List<Chat>.of(salvagedChats);
    try {
      await prefs.setString(backupKey, raw);
    } catch (_) {
      // Бэкап не записался — исходный ключ всё равно не трогаем:
      // запись заблокирована, данные остаются на месте.
    }
  }
}

class Storage {
  SharedPreferences? _prefs;

  Future<void> init() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (_) {
      _prefs = null;
    }
  }

  Future<String?> getString(String key) async {
    try {
      return _prefs?.getString(key);
    } catch (_) {
      return null;
    }
  }

  Future<bool> setString(String key, String value) async {
    try {
      return await _prefs?.setString(key, value) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> remove(String key) async {
    try {
      return await _prefs?.remove(key) ?? false;
    } catch (_) {
      return false;
    }
  }

  bool containsKey(String key) {
    try {
      return _prefs?.containsKey(key) ?? false;
    } catch (_) {
      return false;
    }
  }

  // Provider methods
  Future<Provider?> getProvider() async {
    try {
      final s = _prefs?.getString('provider');
      if (s == null) return null;
      final map = jsonDecode(s) as Map<String, dynamic>;
      final provider = Provider.fromJson(map);
      if (provider.apiKey.trim().isNotEmpty) {
        // Legacy plain-ключ: миграция в Keystore, plain чистится
        // всегда (L50: файл настроек входит в Android Backup).
        final migrated = await secureSecrets.migrateLegacy(
          name: SecretNames.providerApiKey,
          legacyValue: provider.apiKey,
          deleteLegacy: () async {
            await setProvider(provider);
          },
        );
        return Provider(
          id: provider.id,
          name: provider.name,
          baseUrl: provider.baseUrl,
          apiKey: migrated ?? provider.apiKey,
        );
      }
      final key = await secureSecrets.read(SecretNames.providerApiKey);
      return Provider(
        id: provider.id,
        name: provider.name,
        baseUrl: provider.baseUrl,
        apiKey: key ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> setProvider(Provider provider) async {
    try {
      // Секрет — в Keystore (проверенно), plain — без него всегда.
      if (provider.apiKey.trim().isEmpty) {
        await secureSecrets.delete(SecretNames.providerApiKey);
      } else {
        await secureSecrets.writeVerified(
          SecretNames.providerApiKey,
          provider.apiKey,
        );
      }
      return await _prefs?.setString(
            'provider',
            jsonEncode(provider.toJson()),
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  // Preset methods
  Future<List<Preset>> getPresets() async {
    try {
      final s = _prefs?.getString('presets');
      if (s == null) {
        secureSecrets.pruneMemory('preset.', const <String>{});
        return [];
      }
      final list = jsonDecode(s) as List;
      final presets = list
          .map((e) => Preset.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      var hasLegacy = false;
      for (final preset in presets) {
        final name = SecretNames.presetApiKey(preset.id);
        if (preset.apiKey.trim().isNotEmpty) {
          hasLegacy = true;
          await secureSecrets.writeVerified(name, preset.apiKey);
        } else {
          preset.apiKey = await secureSecrets.read(name) ?? '';
        }
      }
      secureSecrets.pruneMemory(
        'preset.',
        <String>{for (final p in presets) SecretNames.presetApiKey(p.id)},
      );
      if (hasLegacy) {
        // L50: plain-список переписывается без секретов всегда
        // (toJson их вырезает), чтобы backup не унёс legacy-ключи.
        await _writePlainPresets(presets);
      }
      return presets;
    } catch (_) {
      return [];
    }
  }

  Future<bool> _writePlainPresets(List<Preset> presets) async {
    try {
      return await _prefs?.setString(
            'presets',
            jsonEncode(presets.map((p) => p.toJson()).toList()),
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setPresets(List<Preset> presets) async {
    try {
      final previousIds = await _plainIds('presets');
      final keepIds = <String>{for (final p in presets) p.id};
      for (final preset in presets) {
        final name = SecretNames.presetApiKey(preset.id);
        if (preset.apiKey.trim().isEmpty) {
          await secureSecrets.delete(name);
        } else {
          await secureSecrets.writeVerified(name, preset.apiKey);
        }
      }
      for (final removedId in previousIds.difference(keepIds)) {
        await secureSecrets.delete(SecretNames.presetApiKey(removedId));
      }
      return await _writePlainPresets(presets);
    } catch (_) {
      return false;
    }
  }

  /// id сущностей из plain-списка без чтения секретов.
  Future<Set<String>> _plainIds(String key) async {
    try {
      final s = _prefs?.getString(key);
      if (s == null) return <String>{};
      final list = jsonDecode(s) as List;
      return <String>{
        for (final e in list)
          if (e is Map && e['id'] != null) e['id'].toString(),
      };
    } catch (_) {
      return <String>{};
    }
  }

  Future<String?> getActivePresetId() async {
    try {
      return _prefs?.getString('activePresetId');
    } catch (_) {
      return null;
    }
  }

  Future<bool> setActivePresetId(String? id) async {
    try {
      return await _prefs?.setString('activePresetId', id ?? '') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<Preset?> getActivePreset() async {
    final id = await getActivePresetId();
    if (id == null || id.isEmpty) return null;
    final all = await getPresets();
    for (final p in all) {
      if (p.id == id) return p;
    }
    return null;
  }

  // Tool methods
  Future<List<Tool>> getTools() async {
    try {
      final s = _prefs?.getString('tools');
      if (s == null) {
        secureSecrets.pruneMemory('tool.', const <String>{});
        return [];
      }
      final list = jsonDecode(s) as List;
      final tools = list
          .map((e) => Tool.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      var hasLegacy = false;
      for (final tool in tools) {
        final name = SecretNames.toolSecrets(tool.id);
        if (tool.hasSecrets) {
          // Legacy: ключ/секретные заголовки ещё в plain JSON.
          hasLegacy = true;
          await secureSecrets.writeVerified(
            name,
            _toolSecretBundle(tool),
          );
        } else {
          final bundle = await secureSecrets.read(name);
          if (bundle != null && bundle.isNotEmpty) {
            _applyToolSecretBundle(tool, bundle);
          }
        }
      }
      secureSecrets.pruneMemory(
        'tool.',
        <String>{for (final t in tools) SecretNames.toolSecrets(t.id)},
      );
      if (hasLegacy) {
        await _writePlainTools(tools);
      }
      return tools;
    } catch (_) {
      return [];
    }
  }

  static String _toolSecretBundle(Tool tool) => jsonEncode(<String, dynamic>{
        'apiKey': tool.apiKey,
        'headers': tool.secretHeaders,
      });

  static void _applyToolSecretBundle(Tool tool, String bundle) {
    try {
      final decoded = jsonDecode(bundle);
      if (decoded is! Map) return;
      final key = decoded['apiKey'];
      if (key is String) tool.apiKey = key;
      final headers = decoded['headers'];
      if (headers is Map) {
        headers.forEach((k, v) {
          if (v != null) tool.headers[k.toString()] = v.toString();
        });
      }
    } catch (_) {}
  }

  Future<bool> _writePlainTools(List<Tool> tools) async {
    try {
      return await _prefs?.setString(
            'tools',
            jsonEncode(tools.map((t) => t.toJson()).toList()),
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setTools(List<Tool> tools) async {
    try {
      final previousIds = await _plainIds('tools');
      final keepIds = <String>{for (final t in tools) t.id};
      for (final tool in tools) {
        final name = SecretNames.toolSecrets(tool.id);
        if (!tool.hasSecrets) {
          await secureSecrets.delete(name);
        } else {
          await secureSecrets.writeVerified(name, _toolSecretBundle(tool));
        }
      }
      for (final removedId in previousIds.difference(keepIds)) {
        await secureSecrets.delete(SecretNames.toolSecrets(removedId));
      }
      return await _writePlainTools(tools);
    } catch (_) {
      return false;
    }
  }

  // Chat list methods
  //
  // SQLite-история: после миграции (квитанция в базе) второй путь
  // читает/пишет ту же базу, что и ChatStore, а исходный JSON в
  // SharedPreferences остаётся нетронутым снимком до миграции.
  // До миграции — прежний путь с guard P0: повреждённая история
  // не превращается в пустой список, который потом запишут
  // поверх: исходная строка уходит в резервный ключ, запись
  // блокируется, вызывающему возвращаются только читаемые
  // записи (salvaged).
  Future<bool> _historyMigrated() async {
    try {
      if (await HistoryDb.shared.receipt() != null) return true;
    } catch (_) {
      // База недоступна: маркер в настройках решает, была ли
      // миграция (тогда к устаревшему JSON не откатываемся).
    }
    return _prefs?.getString(HistoryDb.migratedPrefsKey) == '1';
  }

  Future<List<Chat>> getChats() async {
    if (await _historyMigrated()) {
      try {
        return await HistoryDb.shared.loadAllChats();
      } catch (_) {
        // Миграция была, база не читается: пустой список здесь —
        // честный сигнал ошибки, а setChats в этом состоянии
        // запись не разрешит (см. ниже).
        return [];
      }
    }
    final prefs = _prefs;
    if (prefs == null) return [];
    String? s;
    try {
      s = prefs.getString(ChatHistoryGuard.key);
    } catch (_) {
      // Значение не того типа: исходные данные на месте, запись
      // блокируем, в бэкап кладём текстовое представление.
      await ChatHistoryGuard.markCorrupt(
        prefs,
        '${prefs.get(ChatHistoryGuard.key)}',
        const <Chat>[],
      );
      return [];
    }
    if (s == null) {
      ChatHistoryGuard.markOk();
      return [];
    }
    final result = ChatHistoryGuard.parse(s);
    if (!result.ok) {
      await ChatHistoryGuard.markCorrupt(prefs, s, result.salvaged);
      return List<Chat>.of(result.salvaged);
    }
    ChatHistoryGuard.markOk();
    return result.chats;
  }

  Future<bool> setChats(List<Chat> chats) async {
    // До решения пользователя по повреждённой истории запись
    // запрещена: пустой/частичный список не затирает исходные данные.
    if (ChatHistoryGuard.writeBlocked) return false;
    if (await _historyMigrated()) {
      try {
        await HistoryDb.shared.syncChats(
          chats,
          currentChatId: await HistoryDb.shared.currentChatId(),
        );
        return true;
      } catch (_) {
        return false;
      }
    }
    try {
      return await _prefs?.setString(
            ChatHistoryGuard.key,
            jsonEncode(chats.map((c) => c.toJson()).toList()),
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  // Current chat ID methods
  Future<String?> getCurrentChatId() async {
    try {
      return _prefs?.getString('currentChat');
    } catch (_) {
      return null;
    }
  }

  Future<bool> setCurrentChatId(String? id) async {
    try {
      return await _prefs?.setString('currentChat', id ?? '') ?? false;
    } catch (_) {
      return false;
    }
  }

  // MCP server methods
  Future<List<McpServer>> getMcpServers() async {
    try {
      final s = _prefs?.getString('mcp_servers');
      if (s == null) {
        secureSecrets.pruneMemory('mcp.', const <String>{});
        return [];
      }
      final list = jsonDecode(s) as List;
      final servers = list
          .map((e) => McpServer.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      var hasLegacy = false;
      for (final server in servers) {
        final name = SecretNames.mcpToken(server.id);
        if (server.token.trim().isNotEmpty) {
          hasLegacy = true;
          await secureSecrets.writeVerified(name, server.token);
        } else {
          server.token = await secureSecrets.read(name) ?? '';
        }
      }
      secureSecrets.pruneMemory(
        'mcp.',
        <String>{for (final m in servers) SecretNames.mcpToken(m.id)},
      );
      if (hasLegacy) {
        await _writePlainMcpServers(servers);
      }
      return servers;
    } catch (_) {
      return [];
    }
  }

  Future<bool> _writePlainMcpServers(List<McpServer> servers) async {
    try {
      return await _prefs?.setString(
            'mcp_servers',
            jsonEncode(servers.map((m) => m.toJson()).toList()),
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setMcpServers(List<McpServer> servers) async {
    try {
      final previousIds = await _plainIds('mcp_servers');
      final keepIds = <String>{for (final m in servers) m.id};
      for (final server in servers) {
        final name = SecretNames.mcpToken(server.id);
        if (server.token.trim().isEmpty) {
          await secureSecrets.delete(name);
        } else {
          await secureSecrets.writeVerified(name, server.token);
        }
      }
      for (final removedId in previousIds.difference(keepIds)) {
        await secureSecrets.delete(SecretNames.mcpToken(removedId));
      }
      return await _writePlainMcpServers(servers);
    } catch (_) {
      return false;
    }
  }
  /// L50: стартовый проход по всем legacy plain-секретам коллекций.
  ///
  /// FlutterSharedPreferences.xml входит в Android Backup, поэтому
  /// ни одного plain-секрета в нём остаться не должно, даже если
  /// пользователь ещё не открывал экран инструментов/MCP/provider:
  /// чтения ниже мигрируют секреты в Keystore и переписывают plain
  /// JSON без них. Идемпотентно; ошибки отдельных коллекций не
  /// роняют старт (геттеры сами терпимы к сбоям).
  Future<void> sweepLegacyPlainSecrets() async {
    await getProvider();
    await getPresets();
    await getTools();
    await getMcpServers();
  }
}

final storage = Storage();
