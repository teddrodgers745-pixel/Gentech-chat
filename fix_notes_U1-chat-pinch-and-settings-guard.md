НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL по логу CI run 46891617452 (шаг Analyze Code).

Причина: в коммите 8b71b1e правка метода `_empty` в lib/screens/chat_screen.dart
случайно испортила закрывающую последовательность выражения
`return Padding(child: FilledButton.icon(...))` внутри ListenableBuilder
(кнопка «Войти через Polza AI в 1 клик»). Стало:

    style: FilledButton.styleFrom(...),
      );        // FilledButton.icon закрыт ');' — не там
    },          // builder «закрыт» посреди выражения
      ),        // лишние скобки
    ),

Все 11 ошибок анализатора (expected_token/missing_identifier/dead_code на
строках 2944-2985) — каскад этой единственной синтаксической поломки.

Исправление (минимальное, только эти строки): восстановлена корректная
закрывающая последовательность —

    style: FilledButton.styleFrom(...),
      ),        // FilledButton.icon
    );          // конец return Padding
    },          // конец builder
    ),          // конец ListenableBuilder

Функциональный код не менялся: все правки U1-chat-pinch (_ptLastSeen,
_pruneStalePointers, _resetPinchState, lifecycle-guard, leading-кнопка,
unfocus перед настройками/шторкой/Live) и U1-settings-guard сохранены как есть.
Остальные присланные файлы не тронуты — ошибок по ним анализатор не показывал.
