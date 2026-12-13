НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL по логу CI run 49137913914 (шаг 9 Analyze Code, единственные
fatal-проблемы — два warning `dead_null_aware_expression`):
- lib/widgets/connection_models_panel.dart:282:51 и
  lib/widgets/global_connection_section.dart:268:51 — в семантической
  метке Semantics, введённой L10-model-panel-cleanup, ветка
  «модель выбрана» использует `${dropdownValue ?? ''}`, хотя в этой
  ветке dropdownValue гарантированно не null. Резервный `?? ''`
  удалён → `'Модель: $dropdownValue'` (то же самое значение).
Остальные 49 issues в логе — info (prefer_const_constructors,
deprecated_member_use с `--no-fatal-infos`) — не fatal, не правились
(жёсткое правило HEAL: минимальный фикс строго по логу). Тесты
(a6_oauth_live_refresh_test, l10_model_panel_cleanup_test) не тронуты —
проверяемая метка Semantics не изменилась.
