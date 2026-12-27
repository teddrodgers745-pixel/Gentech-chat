// L49-A: аудит безопасности, часть A.
// Изоляция ключей по точному домену, Keystore-хранение с миграцией
// legacy plain-секретов, OAuth state/callback/single-use, контекст
// поисковой модели для «про это», Gemini Live только с Google-ключом.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/auth/polza_auth_service.dart';
import 'package:gentech_chat/core/auth/routerai_auth_service.dart';
import 'package:gentech_chat/core/generation/active_jobs_store.dart';
import 'package:gentech_chat/core/security/endpoint_policy.dart';
import 'package:gentech_chat/core/security/secure_secret_store.dart';
import 'package:gentech_chat/core/storage.dart';
import 'package:gentech_chat/models/mcp_server.dart';
import 'package:gentech_chat/models/preset.dart';
import 'package:gentech_chat/models/provider.dart';
import 'package:gentech_chat/models/tool.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements SecretBackend {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String name) async => values[name];

  @override
  Future<bool> write(String name, String value) async {
    values[name] = value;
    return true;
  }

  @override
  Future<bool> delete(String name) async {
    values.remove(name);
    return true;
  }
}

class _FailingBackend implements SecretBackend {
  @override
  Future<String?> read(String name) async =>
      throw StateError('keystore unavailable');

  @override
  Future<bool> write(String name, String value) async =>
      throw StateError('keystore unavailable');

  @override
  Future<bool> delete(String name) async =>
      throw StateError('keystore unavailable');
}

final _FakeBackend _backend = _FakeBackend();

Future<void> _reset({
  Map<String, Object> prefs = const <String, Object>{},
  SecretBackend? backend,
}) async {
  _backend.values.clear();
  secureSecrets.debugSetBackend(backend ?? _backend);
  secureSecrets.debugClearMemory();
  SharedPreferences.setMockInitialValues(<String, Object>{
    'apiKey': '',
    'baseUrl': '',
    'model': '',
    'searchMode': 'off',
    'presets': '[]',
    'activePresetId': '',
    ...prefs,
  });
  await storage.init();
  polzaAuth.debugResetSession();
  routerAiAuth.debugResetSession();
  settings.apiKey = '';
  settings.baseUrl = '';
  settings.model = '';
  settings.customSearchApiKey = '';
  await settings.load();
  await presets.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await _reset();
  });

  group('L49-A точный домен', () {
    test('подстрока и суффикс без точки — не провайдер', () {
      expect(EndpointPolicy.isPolzaUrl('https://polza.ai/api/v1'), isTrue);
      expect(EndpointPolicy.isPolzaUrl('https://api.polza.ai/v1'), isTrue);
      expect(EndpointPolicy.isPolzaUrl('https://evilpolza.ai/v1'), isFalse);
      expect(
        EndpointPolicy.isPolzaUrl('https://polza.ai.evil.example/v1'),
        isFalse,
      );
      expect(
        EndpointPolicy.isPolzaUrl('https://polza.ai@evil.example/v1'),
        isFalse,
      );
      expect(
        EndpointPolicy.isRouterAiUrl('https://routerai.ru/api/v1'),
        isTrue,
      );
      expect(
        EndpointPolicy.isRouterAiUrl('https://routerai.ru.evil.example/'),
        isFalse,
      );
      expect(
        EndpointPolicy.isGoogleLiveUrl(
          'https://generativelanguage.googleapis.com/v1beta',
        ),
        isTrue,
      );
      expect(
        EndpointPolicy.isGoogleLiveUrl(
          'https://generativelanguage.googleapis.com.evil.example/',
        ),
        isFalse,
      );
    });

    test('ключ уходит только на свой origin', () {
      expect(
        EndpointPolicy.keyMayGoTo(
          keyOwnerBaseUrl: 'https://polza.ai/api/v1',
          requestUrl: 'https://polza.ai/api/v1/chat/completions',
        ),
        isTrue,
      );
      expect(
        EndpointPolicy.keyMayGoTo(
          keyOwnerBaseUrl: 'https://polza.ai/api/v1',
          requestUrl: 'https://routerai.ru/api/v1/chat/completions',
        ),
        isFalse,
      );
      expect(
        EndpointPolicy.keyMayGoTo(
          keyOwnerBaseUrl: 'https://polza.ai/api/v1',
          requestUrl: 'https://api.polza.ai/v1/chat/completions',
        ),
        isFalse,
        reason: 'другой хост — другой origin, даже внутри домена',
      );
      expect(
        EndpointPolicy.authorizedUri(
          'https://polza.ai/api/v1',
          '/chat/completions',
        )?.host,
        'polza.ai',
      );
      expect(
        EndpointPolicy.authorizedUri('not a url', '/chat/completions'),
        isNull,
      );
    });

    test('подключение инструмента: чужой ключ не подставляется', () {
      // Свой адрес инструмента без своего ключа: ключ Polza не уходит.
      final foreign = EndpointPolicy.resolveToolConnection(
        toolBaseUrl: 'https://search.example.com/v1',
        toolApiKey: '',
        mainBaseUrl: 'https://polza.ai/api/v1',
        mainApiKey: 'pza_main_secret',
      );
      expect(foreign.baseUrl, 'https://search.example.com/v1');
      expect(foreign.apiKey, isEmpty);

      // Свой адрес и свой ключ — пара инструмента.
      final own = EndpointPolicy.resolveToolConnection(
        toolBaseUrl: 'https://search.example.com/v1',
        toolApiKey: 'tool-secret',
        mainBaseUrl: 'https://polza.ai/api/v1',
        mainApiKey: 'pza_main_secret',
      );
      expect(own.apiKey, 'tool-secret');

      // Тот же origin, что у основного, — ключ основного допустим.
      final same = EndpointPolicy.resolveToolConnection(
        toolBaseUrl: 'https://polza.ai/api/v1',
        toolApiKey: '',
        mainBaseUrl: 'https://polza.ai/api/v1',
        mainApiKey: 'pza_main_secret',
      );
      expect(same.apiKey, 'pza_main_secret');

      // Без адреса инструмента ключ инструмента на основной адрес
      // не отправляется: работает пара основного подключения.
      final noBase = EndpointPolicy.resolveToolConnection(
        toolBaseUrl: '',
        toolApiKey: 'tool-secret',
        mainBaseUrl: 'https://polza.ai/api/v1',
        mainApiKey: 'pza_main_secret',
      );
      expect(noBase.baseUrl, 'https://polza.ai/api/v1');
      expect(noBase.apiKey, 'pza_main_secret');
    });

    test('effectiveConfig: evil-домен не считается Polza', () async {
      await _reset(prefs: <String, Object>{
        'apiKey': 'manual-key',
        'baseUrl': 'https://evilpolza.ai/v1',
        'model': 'm',
      });
      final cfg = effectiveConfig();
      expect(cfg.baseUrl, 'https://evilpolza.ai/v1');
      expect(cfg.apiKey, 'manual-key');
      expect(cfg.providerLabel, 'подключения из настроек');
    });
  });

  group('L49-A Gemini Live', () {
    test('без Google-подключения ключа Live нет', () async {
      settings.baseUrl = 'https://polza.ai/api/v1';
      settings.apiKey = 'pza_polza_secret';
      expect(googleLiveApiKey(), isEmpty);
      settings.baseUrl = 'https://routerai.ru/api/v1';
      settings.apiKey = 'sk-router-secret';
      expect(googleLiveApiKey(), isEmpty);
    });

    test('ключ только Google-пресета/настроек', () async {
      await presets.upsert(Preset(
        id: 'google-1',
        name: 'Google',
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
        apiKey: 'google-secret',
        model: 'gemini-live-model',
      ));
      settings.baseUrl = 'https://polza.ai/api/v1';
      settings.apiKey = 'pza_polza_secret';
      expect(googleLiveApiKey(), 'google-secret');
      expect(googleLiveModel(), 'gemini-live-model');
    });
  });

  group('L49-A защищённое хранение и миграция', () {
    test('settings: legacy ключи мигрируют, plain очищается', () async {
      await _reset(prefs: <String, Object>{
        'apiKey': 'legacy-main-key',
        'customSearchApiKey': 'legacy-search-key',
        'baseUrl': 'https://example.com/v1',
      });
      expect(settings.apiKey, 'legacy-main-key');
      expect(settings.customSearchApiKey, 'legacy-search-key');
      expect(_backend.values[SecretNames.settingsApiKey], 'legacy-main-key');
      expect(
        _backend.values[SecretNames.customSearchApiKey],
        'legacy-search-key',
      );
      final p = await SharedPreferences.getInstance();
      expect(p.containsKey('apiKey'), isFalse);
      expect(p.containsKey('customSearchApiKey'), isFalse);
    });

    test('settings: Keystore недоступен — plain всё равно очищается',
        () async {
      // L50: файл настроек входит в Android Backup, поэтому
      // plain-секрет не остаётся в нём даже без подтверждения
      // Keystore; значение живёт в памяти процесса.
      await _reset(
        prefs: <String, Object>{'apiKey': 'legacy-main-key'},
        backend: _FailingBackend(),
      );
      expect(settings.apiKey, 'legacy-main-key');
      final p = await SharedPreferences.getInstance();
      expect(p.containsKey('apiKey'), isFalse,
          reason: 'backup не должен унести plain-ключ');
    });

    test('пресеты: ключ в Keystore, plain JSON без ключа', () async {
      await _reset(prefs: <String, Object>{
        'presets': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'p1',
            'name': 'P1',
            'baseUrl': 'https://example.com/v1',
            'apiKey': 'preset-secret',
            'model': 'm',
          },
        ]),
      });
      expect(presets.items.single.apiKey, 'preset-secret');
      expect(_backend.values[SecretNames.presetApiKey('p1')],
          'preset-secret');
      final p = await SharedPreferences.getInstance();
      expect(p.getString('presets'), isNot(contains('preset-secret')));

      await presets.remove('p1');
      expect(_backend.values.containsKey(SecretNames.presetApiKey('p1')),
          isFalse,
          reason: 'удаление пресета удаляет его секрет');
    });

    test('инструменты/MCP/provider: секреты не в plain JSON', () async {
      final tool = Tool(
        id: 't1',
        name: 'Search',
        type: Tool.typeModel,
        baseUrl: 'https://search.example.com/v1',
        apiKey: 'tool-secret',
        modelId: 'search-model',
        headers: <String, String>{
          'Authorization': 'Bearer header-secret',
          'X-Custom': 'plain-value',
        },
      );
      await storage.setTools(<Tool>[tool]);
      await storage.setMcpServers(<McpServer>[
        McpServer(id: 'm1', name: 'MCP', url: 'https://mcp.example.com',
            token: 'mcp-secret'),
      ]);
      await storage.setProvider(const Provider(
        id: 'pr1',
        name: 'P',
        baseUrl: 'https://example.com/v1',
        apiKey: 'provider-secret',
      ));

      final p = await SharedPreferences.getInstance();
      final plainTools = p.getString('tools') ?? '';
      expect(plainTools, isNot(contains('tool-secret')));
      expect(plainTools, isNot(contains('header-secret')));
      expect(plainTools, contains('plain-value'));
      expect(p.getString('mcp_servers'), isNot(contains('mcp-secret')));
      expect(p.getString('provider'), isNot(contains('provider-secret')));

      final restoredTool = (await storage.getTools()).single;
      expect(restoredTool.apiKey, 'tool-secret');
      expect(restoredTool.headers['Authorization'], 'Bearer header-secret');
      expect(restoredTool.headers['X-Custom'], 'plain-value');
      expect((await storage.getMcpServers()).single.token, 'mcp-secret');
      expect((await storage.getProvider())?.apiKey, 'provider-secret');
    });

    test('active jobs: apiKey в Keystore, plain без ключа', () async {
      await ActiveJobsStore.instance.save(AsyncJobRecord(
        jobId: 'job-l49',
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'job-secret',
        model: 'm',
        prompt: 'p',
      ));
      final p = await SharedPreferences.getInstance();
      expect(p.getString('active_async_jobs'),
          isNot(contains('job-secret')));
      final loaded = await ActiveJobsStore.instance.loadAll();
      expect(loaded.single.apiKey, 'job-secret');
      await ActiveJobsStore.instance.remove('job-l49');
      expect(_backend.values.containsKey(SecretNames.jobApiKey('job-l49')),
          isFalse);
    });

    test('toJson моделей не несёт секретов', () {
      expect(
        jsonEncode(Preset(id: 'x', name: 'X', apiKey: 's3cret').toJson()),
        isNot(contains('s3cret')),
      );
      expect(
        jsonEncode(McpServer(id: 'x', name: 'X', token: 's3cret').toJson()),
        isNot(contains('s3cret')),
      );
      expect(
        jsonEncode(AsyncJobRecord(
          jobId: 'x',
          baseUrl: 'https://example.com',
          apiKey: 's3cret',
          model: 'm',
          prompt: 'p',
        ).toJson()),
        isNot(contains('s3cret')),
      );
    });

    test('Android Backup: секреты исключены, чаты/настройки — нет', () {
      // L50 (решение Tedd 2026-12-27): чаты и настройки
      // восстанавливаются из облачной копии, ключи и токены — нет.
      final patch = File('tools/android_patch.py').readAsStringSync();
      expect(
        patch,
        contains(
            '<exclude domain="sharedpref" path="gentech_secure_secrets.xml"/>'),
      );
      expect(
        patch,
        isNot(contains(
            '<exclude domain="sharedpref" path="FlutterSharedPreferences.xml"/>')),
        reason: 'FlutterSharedPreferences.xml должен попадать в backup',
      );
      expect(patch, contains('dataExtractionRules'));
      expect(patch, contains('fullBackupContent'));
      expect(patch, contains('<cloud-backup>'));
      expect(patch, contains('<device-transfer>'));
    });

    test('стартовый проход вычищает все legacy plain-секреты', () async {
      await _reset(prefs: <String, Object>{
        'chats': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'c1',
            'title': 'Важный чат',
            'messages': <dynamic>[],
          },
        ]),
        'tools': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 't1',
            'name': 'Search',
            'type': 'model',
            'baseUrl': 'https://search.example.com/v1',
            'apiKey': 'legacy-tool-secret',
            'modelId': 'search-model',
            'headers': <String, String>{
              'Authorization': 'Bearer legacy-header-secret',
            },
          },
        ]),
        'mcp_servers': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'm1',
            'name': 'MCP',
            'url': 'https://mcp.example.com',
            'token': 'legacy-mcp-secret',
          },
        ]),
        'provider': jsonEncode(<String, dynamic>{
          'id': 'pr1',
          'name': 'P',
          'baseUrl': 'https://example.com/v1',
          'apiKey': 'legacy-provider-secret',
        }),
        'active_async_jobs': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'kind': 'video',
            'jobId': 'job-legacy',
            'baseUrl': 'https://routerai.ru/api/v1',
            'apiKey': 'legacy-job-secret',
            'model': 'm',
            'prompt': 'p',
            'progress': 10,
            'createdAt': DateTime.now().toIso8601String(),
            'parameters': <String, dynamic>{},
            'cancelled': false,
          },
        ]),
      });
      await storage.sweepLegacyPlainSecrets();
      await ActiveJobsStore.instance.sweepLegacyPlainKeys();

      final p = await SharedPreferences.getInstance();
      final plain = <String>[
        p.getString('tools') ?? '',
        p.getString('mcp_servers') ?? '',
        p.getString('provider') ?? '',
        p.getString('active_async_jobs') ?? '',
      ].join('\n');
      expect(plain, isNot(contains('legacy-tool-secret')));
      expect(plain, isNot(contains('legacy-header-secret')));
      expect(plain, isNot(contains('legacy-mcp-secret')));
      expect(plain, isNot(contains('legacy-provider-secret')));
      expect(plain, isNot(contains('legacy-job-secret')));
      // Чаты проход не трогает: они и должны восстанавливаться.
      expect(p.getString('chats'), contains('Важный чат'));
      // Секреты не потеряны: они в Keystore-бэкенде.
      expect(_backend.values[SecretNames.mcpToken('m1')],
          'legacy-mcp-secret');
      expect(_backend.values[SecretNames.providerApiKey],
          'legacy-provider-secret');
      expect(_backend.values[SecretNames.jobApiKey('job-legacy')],
          'legacy-job-secret');
      expect((await storage.getTools()).single.apiKey,
          'legacy-tool-secret');
    });

    test('восстановление без ключей: чаты на месте, вход нужен заново',
        () async {
      // Состояние нового телефона после restore: чаты и настройки
      // пришли из backup, ключей/токенов нет (Keystore пуст).
      await _reset(prefs: <String, Object>{
        'apiKey': '',
        'baseUrl': 'https://polza.ai/api/v1',
        'model': 'some-model',
        'chats': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'c1',
            'title': 'Восстановленный чат',
            'messages': <dynamic>[],
          },
        ]),
        'presets': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'p1',
            'name': 'P1',
            'baseUrl': 'https://polza.ai/api/v1',
            'apiKey': '',
            'model': 'some-model',
          },
        ]),
        'polza_account_info_v1': jsonEncode(<String, dynamic>{
          'email': 'user@example.com',
        }),
      });
      final chats = await storage.getChats();
      expect(chats.single.title, 'Восстановленный чат');
      expect(settings.apiKey, isEmpty);
      expect(presets.items.single.apiKey, isEmpty);
      await polzaAuth.load();
      await routerAiAuth.load();
      expect(polzaAuth.isAuthenticated, isFalse,
          reason: 'подключение делается заново существующим экраном');
      expect(routerAiAuth.isAuthenticated, isFalse);
    });
  });

  group('L49-A OAuth', () {
    test('PKCE S256: challenge — SHA-256 от verifier', () {
      final pkce = PkcePair.generate();
      final expected = base64UrlEncode(
        sha256.convert(ascii.encode(pkce.codeVerifier)).bytes,
      ).replaceAll('=', '');
      expect(pkce.codeChallenge, expected);
      expect(pkce.state, isNotEmpty);
    });

    test('callback без активной сессии отклоняется', () async {
      final ok = await polzaAuth.handleCallbackUri(Uri.parse(
        'http://127.0.0.1:1234/auth/polza/callback?code=x&state=y',
      ));
      expect(ok, isFalse);
      expect(polzaAuth.isAuthenticated, isFalse);
    });

    test('пустой/неверный state и чужой callback отклоняются, '
        'сессия одноразовая', () async {
      const redirect = 'http://127.0.0.1:18081/auth/polza/callback';

      // Пустой state.
      var pkce = PkcePair.generate();
      polzaAuth.debugSeedPendingPkceForTest(pkce, redirect);
      expect(
        await polzaAuth.handleCallbackUri(
          Uri.parse('$redirect?code=abc'),
        ),
        isFalse,
      );
      // Повторный callback с верным state после расхода сессии — нет.
      expect(
        await polzaAuth.handleCallbackUri(
          Uri.parse('$redirect?code=abc&state=${pkce.state}'),
        ),
        isFalse,
      );

      // Неверный state.
      pkce = PkcePair.generate();
      polzaAuth.debugSeedPendingPkceForTest(pkce, redirect);
      expect(
        await polzaAuth.handleCallbackUri(
          Uri.parse('$redirect?code=abc&state=wrong-state'),
        ),
        isFalse,
      );

      // Чужой порт/путь при верном state.
      pkce = PkcePair.generate();
      polzaAuth.debugSeedPendingPkceForTest(pkce, redirect);
      expect(
        await polzaAuth.handleCallbackUri(Uri.parse(
          'http://127.0.0.1:9999/auth/polza/callback'
          '?code=abc&state=${pkce.state}',
        )),
        isFalse,
      );
      pkce = PkcePair.generate();
      polzaAuth.debugSeedPendingPkceForTest(pkce, redirect);
      expect(
        await polzaAuth.handleCallbackUri(Uri.parse(
          'http://127.0.0.1:18081/auth/routerai/callback'
          '?code=abc&state=${pkce.state}',
        )),
        isFalse,
      );
      expect(polzaAuth.isAuthenticated, isFalse);
    });

    test('точный callback с верным state принимается один раз', () async {
      const redirect = 'http://127.0.0.1:18082/auth/routerai/callback';
      final pkce = PkcePair.generate();
      routerAiAuth.debugSeedPendingPkceForTest(pkce, redirect);
      final uri = Uri.parse(
        '$redirect?error=access_denied&state=${pkce.state}',
      );
      expect(await routerAiAuth.handleCallbackUri(uri), isFalse,
          reason: 'провайдер отклонил вход');
      expect(routerAiAuth.errorMessage, contains('отклонена'));
      // Повтор того же callback не принимается.
      expect(await routerAiAuth.handleCallbackUri(uri), isFalse);
    });
  });

  group('L49-A поиск инструментом: контекст темы', () {
    final history = <Map<String, dynamic>>[
      <String, dynamic>{
        'role': 'system',
        'content': 'system-secret-instruction',
      },
      <String, dynamic>{
        'role': 'user',
        'content': 'Расскажи про CRISPR и редактирование генома',
      },
      <String, dynamic>{
        'role': 'assistant',
        'content': 'CRISPR — система редактирования ДНК...',
      },
      <String, dynamic>{
        'role': 'user',
        'content': 'Найди новости про это',
      },
    ];

    test('«про это» получает короткий контекст без system', () {
      final context =
          ChatService.searchContextForTest(history, 'Найди новости про это');
      expect(context, contains('CRISPR'));
      expect(context, isNot(contains('system-secret-instruction')));
      expect(context, isNot(contains('Найди новости про это')),
          reason: 'сам запрос в контекст не дублируется');
    });

    test('самостоятельный запрос контекста не получает', () {
      expect(
        ChatService.searchContextForTest(
          history,
          'Какая погода в Москве завтра и послезавтра по часам?',
        ),
        isEmpty,
      );
    });
  });
}
