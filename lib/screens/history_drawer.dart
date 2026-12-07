// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/utils/currency_format.dart';
import '../features/gallery/artifacts_gallery_screen.dart';
import '../models/chat.dart';

class HistoryDrawer extends StatelessWidget {
  /// false во время генерации ответа: переключать чаты нельзя.
  final bool enabled;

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
  });

  String _fmt(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<bool> _confirmDelete(BuildContext context, String title) async {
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

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[store, settings]),
          builder: (context, _) {
            final p = settings.palette;
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Чаты',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: p.text,
                      ),
                    ),
                  ),
                ),
                ListTile(
                  leading: Icon(Icons.add_comment_outlined, color: p.accent),
                  title: const Text('Новый чат'),
                  enabled: enabled,
                  onTap: () {
                    store.startNew();
                    // L6a: новый чат (если создан лениво) фиксирует
                    // текущую активную модель как модель этого чата.
                    final current = store.current;
                    if (current != null) onChatOpening?.call(current);
                    Navigator.pop(context);
                    onOpened();
                  },
                ),
                ListTile(
                  leading:
                      Icon(Icons.photo_library_outlined, color: p.accent),
                  title: const Text('Галерея'),
                  subtitle: Text(
                    'Сгенерированные изображения и видео',
                    style: TextStyle(color: p.muted, fontSize: 12),
                  ),
                  onTap: () {
                    final nav = Navigator.of(context);
                    nav.pop();
                    nav.push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ArtifactsGalleryScreen(),
                      ),
                    );
                  },
                ),
                const Divider(height: 1),
                Expanded(
                  child: store.chats.isEmpty
                      ? Center(
                          child: Text(
                            'Пока пусто',
                            style: TextStyle(color: p.muted),
                          ),
                        )
                      : ListView.builder(
                          itemCount: store.chats.length,
                          itemBuilder: (context, i) {
                            final c = store.chats[i];
                            return Dismissible(
                              key: ValueKey(c.id),
                              direction: DismissDirection.endToStart,
                              background: Container(
                                color: const Color(0xFFB3261E),
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 20),
                                child: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.white,
                                ),
                              ),
                              confirmDismiss: (_) => _confirmDelete(context, c.title),
                              onDismissed: (_) => store.delete(c),
                              child: ListTile(
                                selected: c == store.current,
                                selectedTileColor: p.userBg,
                                title: Text(
                                  c.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      settings.showCost
                                          ? '${c.messages.length} сообщ. · '
                                              '≈ ${CurrencyFormat.format(c.totalCost, settings.currency)}'
                                          : '${c.messages.length} сообщ.',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                    Text(
                                      _fmt(c.updatedAt),
                                      style: TextStyle(
                                        color: p.muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: enabled
                                    ? () {
                                        // L6a: модель чата
                                        // восстанавливается ДО
                                        // активации — шапка быстрого
                                        // доступа и панель ввода
                                        // показывают модель этого
                                        // чата сразу после перехода.
                                        onChatOpening?.call(c);
                                        store.open(c);
                                        Navigator.pop(context);
                                        onOpened();
                                      }
                                    : null,
                              ),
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
