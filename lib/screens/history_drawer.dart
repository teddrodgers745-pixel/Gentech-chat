// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/finance/money.dart';
import '../core/models/message_part.dart';
import '../core/utils/currency_format.dart';
import '../features/gallery/artifacts_gallery_screen.dart';
import '../models/chat.dart';

/// Тип чата для иконки в истории (L6b): текст / картинка / видео / аудио.
enum ChatKind { text, image, video, audio }

/// Раздел истории (L6b): заголовок периода и чаты этого периода.
class HistorySection {
  final String label;
  final List<Chat> chats;
  const HistorySection(this.label, this.chats);
}

/// Диалог подтверждения удаления чата. Используется и свайпом,
/// и long-press меню — подтверждение обязательно (L6b).
Future<bool> confirmDeleteChat(BuildContext context, String title) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Удалить чат?'),
      content: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Удалить'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Карточка-действие истории («Новый чат», «Галерея»).
///
/// Вечер 2026-12-31 (Tedd): две большие медные плиты при смене темы
/// выглядели плохо. Теперь это две компактные карточки в одном ряду:
/// «Новый чат» — медная, «Галерея» — нейтральная поверхность темы с
/// рамкой и обычным цветом текста; обе хорошо читаются в тёмной и
/// светлой теме, размер одинаковый.
class HistoryActionTile extends StatelessWidget {
  /// Ключ ставится на внутренний контейнер — по нему тест читает
  /// декорацию и размер.
  final Key containerKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool enabled;
  final VoidCallback onTap;
  final Color accent;
  final Color muted;

  /// Медная заливка главной карточки («Новый чат»).
  final bool filled;

  /// Фон/текст/рамка нейтральной карточки («Галерея») из палитры
  /// темы; без них — прозрачный акцент, как раньше.
  final Color? background;
  final Color? foreground;
  final Color? borderColor;

  const HistoryActionTile({
    required this.containerKey,
    required this.icon,
    required this.title,
    required this.onTap,
    required this.accent,
    required this.muted,
    this.subtitle,
    this.enabled = true,
    this.filled = false,
    this.background,
    this.foreground,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    // Тёмный текст на меди: белый на #D99A6C даёт контраст 2.39:1,
    // графитовый — 7.27:1 (аудит Astra).
    final fg = filled
        ? const Color(0xFF25180F)
        : (foreground ?? accent);
    final bg = filled
        ? accent
        : (background ?? accent.withOpacity(0.08));
    return Container(
      key: containerKey,
      height: 68,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: filled
            ? null
            : Border.all(
                color: borderColor ?? accent.withOpacity(0.35)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: enabled ? onTap : null,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: filled ? fg : accent, size: 24),
              const SizedBox(height: 6),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  style: TextStyle(color: muted, fontSize: 12),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Список чатов истории: группировка по периодам, иконка типа слева,
/// без дат справа, удаление свайпом и через long-press меню (L6b).
class HistoryChatList extends StatelessWidget {
  final List<Chat> chats;
  final Chat? currentChat;
  final bool enabled;

  /// L41: чаты с живой генерацией — индикатор в строке списка,
  /// генерация живёт в своём чате при свободной навигации.
  final Set<String> generatingChatIds;

  /// Показывать ли «≈ стоимость» в подстроке строки чата.
  final bool showCost;
  final String currency;

  final Color? selectedColor;
  final Color? subtitleColor;
  final Color? headerColor;
  final Color? textColor;
  final Color? accentColor;

  final ValueChanged<Chat> onOpen;
  final ValueChanged<Chat> onDelete;

  const HistoryChatList({
    super.key,
    required this.chats,
    required this.onOpen,
    required this.onDelete,
    this.currentChat,
    this.enabled = true,
    this.generatingChatIds = const <String>{},
    this.showCost = false,
    this.currency = 'RUB',
    this.selectedColor,
    this.subtitleColor,
    this.headerColor,
    this.textColor,
    this.accentColor,
  });

  static bool _hasAny(String value, List<String> keys) {
    for (final k in keys) {
      if (value.contains(k)) return true;
    }
    return false;
  }

  /// Тип чата: сначала по сохранённой модели чата (L6a), когда она
  /// есть и опознаётся; иначе — по содержимому чата (части сообщений
  /// и маршрут исходной генерации).
  static ChatKind kindOf(Chat c) {
    // SQLite-история: сообщения чата могут быть ещё не загружены —
    // вид берётся из сохранённого при записи, а не из пустого
    // списка (иначе медиа-чаты стали бы текстовыми до открытия).
    if (!c.messagesLoaded && c.storedKind.isNotEmpty) {
      return switch (c.storedKind) {
        'video' => ChatKind.video,
        'image' => ChatKind.image,
        'audio' => ChatKind.audio,
        _ => ChatKind.text,
      };
    }
    final m = c.modelId.toLowerCase();
    if (m.isNotEmpty) {
      if (_hasAny(m, const <String>[
        'video', 'seedance', 'veo', 'sora', 'kling', 'wan-', 'pixverse', 'runway',
      ])) {
        return ChatKind.video;
      }
      if (_hasAny(m, const <String>[
        'image', 'flux', 'seedream', 'imagen', 'dall', 'midjourney',
        'stable', 'sdxl', 'ideogram', 'recraft',
      ])) {
        return ChatKind.image;
      }
      if (_hasAny(m, const <String>[
        'tts', 'speech', 'voice', 'audio', 'suno',
      ])) {
        return ChatKind.audio;
      }
    }
    for (final msg in c.messages) {
      for (final part in msg.parts) {
        if (part is VideoPart) return ChatKind.video;
        if (part is ImagePart) return ChatKind.image;
      }
      final route = msg.generationSnapshot?.route ?? '';
      if (route == 'video') return ChatKind.video;
      if (route == 'image') return ChatKind.image;
    }
    return ChatKind.text;
  }

  static IconData iconOf(Chat c) {
    switch (kindOf(c)) {
      case ChatKind.image:
        return Icons.image_outlined;
      case ChatKind.video:
        return Icons.videocam_outlined;
      case ChatKind.audio:
        return Icons.graphic_eq;
      case ChatKind.text:
        return Icons.chat_bubble_outline;
    }
  }

  /// Иконка типа среднего размера (не мелкая и не огромная) с ключом,
  /// по которому тест находит её для конкретного чата.
  static Widget typeIcon(Chat c, {Color? color}) => Icon(
        iconOf(c),
        size: 24,
        color: color,
        key: ValueKey<String>('chat_icon_${c.id}'),
      );

  /// Группировка чатов по createdAt в часовом поясе устройства:
  /// «Сегодня», «Вчера», остальные — «Ранеe». Порядок разделов и
  /// порядок чатов внутри раздела сохраняется.
  static List<HistorySection> groupChats(List<Chat> chats) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final todayChats = <Chat>[];
    final yesterdayChats = <Chat>[];
    final earlier = <Chat>[];
    for (final c in chats) {
      final d =
          DateTime(c.createdAt.year, c.createdAt.month, c.createdAt.day);
      if (d == today) {
        todayChats.add(c);
      } else if (d == yesterday) {
        yesterdayChats.add(c);
      } else {
        earlier.add(c);
      }
    }
    return <HistorySection>[
      if (todayChats.isNotEmpty) HistorySection('Сегодня', todayChats),
      if (yesterdayChats.isNotEmpty) HistorySection('Вчера', yesterdayChats),
      if (earlier.isNotEmpty) HistorySection('Ранее', earlier),
    ];
  }

  Future<void> _showRowMenu(BuildContext context, Chat c) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(
                Icons.delete_outline,
                color: Color(0xFFB3261E),
              ),
              title: const Text('Удалить чат'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (action != 'delete' || !context.mounted) return;
    if (await confirmDeleteChat(context, c.title)) onDelete(c);
  }

  Widget _chatRow(BuildContext context, Chat c) {
    final generating = generatingChatIds.contains(c.id);
    // Итог чата сходится с журналом: исторический снимок до журнала
    // + операции журнала. totalCost после перехода не растёт и
    // показывается только пока журнал не инициализировался.
    final financeNano = c.financeTotalNano;
    final costText = financeNano == null
        ? CurrencyFormat.format(c.totalCost, currency)
        : currency.trim().toUpperCase() == 'RUB'
            ? Money.rubText(financeNano)
            : CurrencyFormat.format(
                financeNano / Money.nanoPerUnit,
                currency,
              );
    final subtitle = generating
        ? 'Идёт генерация…'
        : showCost
            ? '${c.messageCount} сообщ. · ≈ $costText'
            : '${c.messageCount} сообщ.';
    return Dismissible(
      key: ValueKey<String>('chat_row_${c.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: const Color(0xFFB3261E),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(Icons.delete_outline, color: Colors.white),
      ),
      confirmDismiss: (_) => confirmDeleteChat(context, c.title),
      onDismissed: (_) => onDelete(c),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: ListTile(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        selected: c.id == currentChat?.id,
        selectedTileColor: selectedColor,
        leading: typeIcon(
          c,
          color: c.id == currentChat?.id ? accentColor : subtitleColor,
        ),
        title: Text(
          c.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: textColor,
            fontWeight: c.id == currentChat?.id
                ? FontWeight.w600
                : FontWeight.w400,
          ),
        ),
        subtitle: Text(
          // Даты в подстроке больше нет (L6b): только счётчик и стоимость.
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: subtitleColor, fontSize: 12),
        ),
        trailing: generating
            ? SizedBox(
                key: ValueKey<String>('chat_generating_${c.id}'),
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: selectedColor,
                ),
              )
            : null,
        onTap: enabled ? () => onOpen(c) : null,
        onLongPress: enabled ? () => _showRowMenu(context, c) : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    for (final s in groupChats(chats)) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
          child: Text(
            s.label.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
              color: headerColor,
            ),
          ),
        ),
      );
      for (final c in s.chats) {
        children.add(_chatRow(context, c));
      }
    }
    return ListView(children: children);
  }
}

class HistoryDrawer extends StatefulWidget {
  /// L41: история доступна всегда, в том числе во время
  /// генерации в другом чате.
  final bool enabled;

  /// L41: чаты с живой генерацией для индикатора в списке.
  final Set<String> generatingChatIds;

  /// L41: вызывается перед созданием нового чата (черновики).
  final VoidCallback? onNewChat;

  /// Вызывается после открытия или создания чата (прокрутка вниз и т.п.).
  final VoidCallback onOpened;

  /// L6a-perchat-model-restore: вызывается ПЕРЕД активацией чата
  /// (открытие пункта истории либо создание нового чата) с чатом,
  /// который станет текущим. Владелец шторки (ChatScreen)
  /// восстанавливает по чату его модель (см. applyChatModel) либо
  /// фиксирует на новом/старом чате текущую активную модель. null —
  /// прежнее поведение (только store.open/startNew).
  final void Function(Chat chat)? onChatOpening;

  const HistoryDrawer({
    super.key,
    required this.enabled,
    required this.onOpened,
    this.onChatOpening,
    this.generatingChatIds = const <String>{},
    this.onNewChat,
  });

  @override
  State<HistoryDrawer> createState() => _HistoryDrawerState();
}

class _HistoryDrawerState extends State<HistoryDrawer> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final onNewChat = widget.onNewChat;
    final onChatOpening = widget.onChatOpening;
    final onOpened = widget.onOpened;
    final generatingChatIds = widget.generatingChatIds;
    final p0 = settings.palette;
    return Drawer(
      backgroundColor: p0.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
      ),
      child: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[store, settings]),
          builder: (context, _) {
            final p = settings.palette;
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'GenTech',
                          style: TextStyle(
                            fontFamily: 'PT Serif',
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            color: p.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Вечер 2026-12-31 (Tedd): «Новый чат» и «Галерея»
                // компактными карточками в одном ряду, а не двумя
                // медными плитами на всю ширину.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: HistoryActionTile(
                          containerKey: const Key('history_action_new'),
                          icon: Icons.add,
                          title: 'Новый чат',
                          accent: p.accent,
                          muted: p.muted,
                          filled: true,
                          enabled: enabled,
                          onTap: () {
                            onNewChat?.call();
                            store.startNew();
                            // L6a: новый чат (если создан лениво)
                            // фиксирует текущую активную модель как
                            // модель этого чата.
                            final current = store.current;
                            if (current != null) {
                              onChatOpening?.call(current);
                            }
                            Navigator.pop(context);
                            onOpened();
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: HistoryActionTile(
                          containerKey:
                              const Key('history_action_gallery'),
                          icon: Icons.photo_library_outlined,
                          title: 'Галерея',
                          accent: p.accent,
                          muted: p.muted,
                          background: p.card,
                          foreground: p.text,
                          borderColor: p.border,
                          enabled: enabled,
                          onTap: () {
                            final nav = Navigator.of(context);
                            nav.pop();
                            nav.push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    const ArtifactsGalleryScreen(),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                // Поиск по чатам (вечер 2026-12-31): по названию,
                // живьём при вводе, сброс крестиком.
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                  child: TextField(
                    key: const ValueKey('history_chat_search'),
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(color: p.text, fontSize: 15),
                    decoration: InputDecoration(
                      hintText: 'Поиск по чатам',
                      hintStyle: TextStyle(color: p.muted),
                      prefixIcon:
                          Icon(Icons.search, size: 20, color: p.muted),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Сбросить поиск',
                              icon: Icon(Icons.clear,
                                  size: 20, color: p.muted),
                              onPressed: () =>
                                  setState(_search.clear),
                            ),
                      isDense: true,
                      filled: true,
                      fillColor: p.card,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: p.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: p.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: p.accent),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final query = _search.text.trim().toLowerCase();
                      final visible = query.isEmpty
                          ? store.chats
                          : store.chats
                              .where((c) =>
                                  c.title.toLowerCase().contains(query))
                              .toList();
                      if (visible.isEmpty) {
                        return Center(
                          child: Text(
                            query.isEmpty
                                ? 'Пока пусто'
                                : 'Ничего не нашлось',
                            style: TextStyle(color: p.muted),
                          ),
                        );
                      }
                      return HistoryChatList(
                          chats: visible,
                          currentChat: store.current,
                          enabled: enabled,
                          generatingChatIds: generatingChatIds,
                          showCost: settings.showCost,
                          currency: settings.currency,
                          selectedColor: p.userBg,
                          subtitleColor: p.muted,
                          headerColor: p.accent.withOpacity(0.85),
                          textColor: p.text,
                          accentColor: p.accent,
                          onOpen: (c) {
                            // L6a: модель чата восстанавливается ДО
                            // активации — шапка быстрого доступа и
                            // панель ввода показывают модель этого
                            // чата сразу после перехода.
                            onChatOpening?.call(c);
                            store.open(c);
                            Navigator.pop(context);
                            onOpened();
                          },
                          onDelete: (c) => store.delete(c),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
