// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/material.dart';

import 'app_state.dart';
import 'core/auth/polza_auth_service.dart';
import 'core/auth/routerai_auth_service.dart';
import 'core/catalog/provider_catalog_service.dart';
import 'core/generation/active_jobs_store.dart';
import 'core/generation/generation_capability_resolver.dart';
import 'core/generation/reasoning_capability_resolver.dart';
import 'core/generation/search_capability_resolver.dart';
import 'core/storage.dart';
import 'features/onboarding/onboarding_state.dart';
import 'models/tool.dart';
import 'screens/chat_screen.dart';
import 'screens/onboarding_screen.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await storage.init();
  // L50: чаты и настройки входят в Android Backup, секреты — нет.
  // До загрузки экранов вычищаем все legacy plain-секреты из файла
  // настроек в Keystore, чтобы облачная копия их не унесла.
  await storage.sweepLegacyPlainSecrets();
  await ActiveJobsStore.instance.sweepLegacyPlainKeys();
  await settings.load();
  await store.load();
  await presets.load();
  await polzaAuth.load();
  await routerAiAuth.load();
  await _seedDefaultTools();
  runApp(const GenTechChatApp());

  // Фоновая синхронизация уровней reasoning с каталогом OpenRouter:
  // запуск приложения не блокируется, сбой сети не влияет на работу.
  unawaited(_syncReasoningCapabilities());
  // Фоновая синхронизация медиа-параметров (видео/картинки) с OpenRouter:
  // TTL кэша 7 дней, сбой сети не влияет на запуск приложения.
  unawaited(_syncMediaCapabilities());
  // Фоновая синхронизация данных о нативном веб-поиске с OpenRouter:
  // TTL кэша 7 дней, сбой сети не влияет на запуск приложения.
  unawaited(_syncSearchCapabilities());
  // Фоновая синхронизация каталога моделей по подключениям (пресеты,
  // глобальные настройки, Polza-сессия): TTL 24 часа на подключение,
  // сбой сети не влияет на запуск приложения.
  unawaited(_syncProviderCatalog());
}

/// Загружает кэш каталога моделей по подключениям и обновляет его
/// (GET {baseUrl}/models для каждого подключения, TTL 24 часа).
/// Любая ошибка игнорируется: прежний кэш остаётся в силе.
Future<void> _syncProviderCatalog() async {
  try {
    await providerCatalog.syncAll();
  } catch (_) {
    // Не критично: каталог недоступен до следующей успешной синхронизации.
  }
}

/// Загружает сохранённый кэш данных о нативном поиске и обновляет его
/// по публичному эндпоинту OpenRouter /models. Любая ошибка игнорируется:
/// supportsNativeSearch в этом случае работает по fallback-префиксу.
Future<void> _syncSearchCapabilities() async {
  try {
    await SearchCapabilityResolver.loadCache();
    await SearchCapabilityResolver.syncCapabilities();
  } catch (_) {
    // Не критично: определение поиска продолжает работать по fallback.
  }
}

/// Загружает сохранённый кэш медиа-параметров и обновляет его по
/// эндпоинтам OpenRouter (видео и изображения). Любая ошибка игнорируется:
/// getCapability в этом случае вернёт null.
Future<void> _syncMediaCapabilities() async {
  try {
    await GenerationCapabilityResolver.loadCache();
    await GenerationCapabilityResolver.syncCapabilities();
  } catch (_) {
    // Не критично: параметры недоступны до следующей успешной синхронизации.
  }
}

/// Загружает сохранённый кэш уровней reasoning и обновляет его по
/// публичному эндпоинту OpenRouter /models. Любая ошибка игнорируется:
/// getCapability в этом случае отдаёт fallback.
Future<void> _syncReasoningCapabilities() async {
  try {
    await ReasoningCapabilityResolver.loadCache();
    await ReasoningCapabilityResolver.syncCapabilities();
  } catch (_) {
    // Не критично: интерфейс продолжает работать с fallback-уровнями.
  }
}

/// Базовые инструменты, которые появляются в списке по умолчанию:
/// «Погода», «Википедия» и «Калькулятор» (открытые GET-эндпоинты без ключей).
/// Инструмент добавляется, только если инструмента с таким именем ещё нет,
/// поэтому пользовательские инструменты никогда не перезаписываются.
Future<void> _seedDefaultTools() async {
  try {
    final tools = await storage.getTools();
    final names = <String>{for (final t in tools) t.name};
    final defaults = <Tool>[
      Tool(
        id: newId(),
        name: 'Погода',
        description: 'Текущая погода: температура и ветер по открытому API.',
        endpoint:
            'https://api.open-meteo.com/v1/forecast?latitude=55.75&longitude=37.61&current_weather=true',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {}, "required": []}',
      ),
      Tool(
        id: newId(),
        name: 'Википедия',
        description: 'Поиск статей в энциклопедии по запросу.',
        endpoint:
            'https://ru.wikipedia.org/w/api.php?action=query&list=search&utf8=&format=json&srsearch={query}',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {"query": {"type": "string", '
            '"description": "Поисковый запрос"}}, "required": ["query"]}',
      ),
      Tool(
        id: newId(),
        name: 'Калькулятор',
        description: 'Вычисление математических выражений.',
        endpoint: 'https://api.mathjs.org/v4/?expr={query}',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {"query": {"type": "string", '
            '"description": "Математическое выражение, например 2*(3+4)"}}, '
            '"required": ["query"]}',
      ),
      Tool(
        id: newId(),
        name: 'Курсы валют',
        description: 'Актуальные курсы мировых валют относительно доллара США.',
        endpoint: 'https://open.er-api.com/v6/latest/USD',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {}, "required": []}',
      ),
      Tool(
        id: newId(),
        name: 'IP Геолокация',
        description: 'Определяет страну, город и провайдера по IP-адресу.',
        endpoint: 'http://ip-api.com/json/{query}',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {"query": {"type": "string", '
            '"description": "IP-адрес для проверки"}}, "required": ["query"]}',
      ),
      Tool(
        id: newId(),
        name: 'arXiv',
        description: 'Поиск научных статей и препринтов по запросу.',
        endpoint: 'http://export.arxiv.org/api/query?search_query=all:{query}',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {"query": {"type": "string", '
            '"description": "Поисковый запрос"}}, "required": ["query"]}',
      ),
      Tool(
        id: newId(),
        name: 'Hacker News',
        description: 'Идентификаторы самых популярных новостей сообщества.',
        endpoint: 'https://hacker-news.firebaseio.com/v0/topstories.json',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {}, "required": []}',
      ),
      Tool(
        id: newId(),
        name: 'Чтение страниц',
        description:
            'Загружает страницу по указанному URL и возвращает её текст (fetch).',
        endpoint: '{query}',
        method: 'GET',
        parametersSchema:
            '{"type": "object", "properties": {"query": {"type": "string", '
            '"description": "Полный URL страницы, начиная с http:// или '
            'https://"}}, "required": ["query"]}',
      ),
    ];
    var changed = false;
    for (final t in defaults) {
      if (names.contains(t.name)) continue;
      tools.add(t);
      changed = true;
    }
    if (changed) await storage.setTools(tools);
  } catch (_) {
    // Хранилище недоступно — не блокируем запуск приложения.
  }
}

class GenTechChatApp extends StatelessWidget {
  const GenTechChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return MaterialApp(
          title: 'GenTech Chat',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(settings.palette),
          home: const SplashScreen(),
        );
      },
    );
  }
}

/// Экран-заставка: тёмный тёплый фон (#1B1A19, как у приложения),
/// в центре — белый скруглённый квадрат (радиус 28) с одной медной
/// искрой-логотипом. Без подписи: чистый минималистичный квадрат.
/// Через 500 мс плавный переход: без подключения и без пройденной
/// настройки — на онбординг первого запуска, иначе на ChatScreen.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      // L67-first-launch: онбординг только когда нет ни одного
      // подключённого провайдера и настройка ещё не пройдена/
      // не пропущена. Существующий пользователь с подключением
      // идёт в чат как раньше; флаг онбординга выставляется молча,
      // чтобы отключение позже не возвращало первый запуск.
      final hasConnection = liveHasConnection();
      if (hasConnection && !settings.onboardingDone) {
        unawaited(settings.markOnboardingDone());
      }
      final showOnboarding = shouldShowOnboarding(
        hasConnection: hasConnection,
        onboardingDone: settings.onboardingDone,
      );
      Navigator.of(context).pushReplacement(
        PageRouteBuilder(
          pageBuilder: (routeContext, __, ___) => showOnboarding
              ? OnboardingScreen(
                  onFinished: () =>
                      _openChatAfterOnboarding(routeContext),
                  onSkipped: () =>
                      _openChatAfterOnboarding(routeContext),
                )
              : const ChatScreen(),
          transitionsBuilder: (_, anim, __, child) {
            return FadeTransition(opacity: anim, child: child);
          },
          transitionDuration: const Duration(milliseconds: 400),
        ),
      );
    });
  }

  /// L67-first-launch: настройка пройдена или пропущена «Позже» —
  /// флаг сохраняется, открывается главная с четырьмя действиями.
  void _openChatAfterOnboarding(BuildContext onboardingContext) {
    unawaited(settings.markOnboardingDone());
    Navigator.of(onboardingContext).pushReplacement(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => const ChatScreen(),
        transitionsBuilder: (_, anim, __, child) {
          return FadeTransition(opacity: anim, child: child);
        },
        transitionDuration: const Duration(milliseconds: 400),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1B1A19),
      body: Center(
        child: Container(
          width: 104,
          height: 104,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(28),
          ),
          child: const Center(
            child: Icon(
              Icons.android,
              size: 52,
              color: Color(0xFFD99A6C),
            ),
          ),
        ),
      ),
    );
  }
}

// build trigger
// build trigger re-run
// build trigger 3
