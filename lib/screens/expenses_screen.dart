// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/finance/finance_ledger.dart';
import '../core/finance/money.dart';
import '../theme.dart';
import '../widgets/settings_section_card.dart';

/// Экран расходов: финансовый журнал и бюджеты GenTech.
///
/// Вход — из секции «ЭКОНОМИКА» настроек, рядом с показом стоимости.
/// Баланс провайдера и лимит ключа живут в карточках подключений и
/// сюда не смешиваются: здесь только траты этого приложения по его
/// журналу и бюджеты GenTech. Честная граница сказана прямо на
/// экране: тот же ключ в другом месте журналу не виден.
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, this.ledger});

  /// Для тестов; в приложении — журнал общей базы истории.
  final FinanceLedger? ledger;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  FinanceLedger get _ledger => widget.ledger ?? store.financeLedger;

  FinanceSummary? _summary;
  Object? _error;
  bool _loading = true;

  final _actionController = TextEditingController();
  final _dayController = TextEditingController();
  final _monthController = TextEditingController();
  final _auxController = TextEditingController();
  bool _strict = false;
  bool _budgetFieldsSeeded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _actionController.dispose();
    _dayController.dispose();
    _monthController.dispose();
    _auxController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final summary = await _ledger.summary();
      if (!mounted) return;
      if (!_budgetFieldsSeeded) {
        _budgetFieldsSeeded = true;
        _actionController.text =
            Money.inputText(summary.budgets.actionLimitNano);
        _dayController.text = Money.inputText(summary.budgets.dayLimitNano);
        _monthController.text =
            Money.inputText(summary.budgets.monthLimitNano);
        _auxController.text =
            Money.inputText(summary.budgets.auxDayLimitNano);
        _strict = summary.budgets.strict;
      }
      setState(() {
        _summary = summary;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _saveBudgets() async {
    int? parse(TextEditingController c, String label) {
      final raw = c.text.trim();
      if (raw.isEmpty) return null;
      final nano = Money.parseUserAmount(raw);
      if (nano == null) {
        throw FormatException('$label: введите сумму в рублях, '
            'например 100 или 100,50. Пустое поле — без лимита.');
      }
      return nano;
    }

    try {
      final settings = BudgetSettings(
        actionLimitNano: parse(_actionController, 'Лимит на действие'),
        dayLimitNano: parse(_dayController, 'Бюджет на день'),
        monthLimitNano: parse(_monthController, 'Бюджет на месяц'),
        auxDayLimitNano:
            parse(_auxController, 'Лимит вспомогательных моделей'),
        strict: _strict,
      );
      await _ledger.saveBudgets(settings);
      if (!mounted) return;
      _snack('Бюджеты сохранены');
      await _load();
    } on FormatException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Не удалось сохранить бюджеты: $e');
    }
  }

  Future<void> _closeReservation(FinanceReservation r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Закрыть резерв?'),
        content: Text(
          'Резерв держится, потому что провайдер мог списать деньги, '
          'а цена не уточнилась. Закрывайте, только если уверены, что '
          'списания не было или оно уже учтено.\n\n'
          '${FinanceKind.label(r.kind)}'
          '${r.modelId.isEmpty ? '' : ' · ${r.modelId}'}'
          '${r.maxNano == null ? ' · максимум неизвестен' : ' · до ${Money.rubText(r.maxNano!)}'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Закрыть резерв'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _ledger.closeReservationManually(r.id);
    if (!mounted) return;
    await _load();
  }

  String _providerLabel(String id) => switch (id) {
        'polza' => 'Polza AI',
        'routerai' => 'RouterAI',
        '' => 'Провайдер не указан',
        _ => id,
      };

  String _dateText(DateTime t) {
    final d = t.day.toString().padLeft(2, '0');
    final m = t.month.toString().padLeft(2, '0');
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return '$d.$m ${hh}:$mm';
  }

  Widget _section(Palette p, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Text(
        title,
        style: TextStyle(
          color: p.muted,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _amountRow(
    Palette p,
    String label,
    String value, {
    String subtitle = '',
    bool strong = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 15,
                    fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: TextStyle(color: p.muted, fontSize: 12),
                  ),
              ],
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: p.text,
              fontSize: 15,
              fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _budgetField(
    TextEditingController controller,
    String label,
    String hint,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          suffixText: '₽',
          helperText: 'Пусто — без лимита',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = settings.palette;
    final summary = _summary;
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.bg,
        foregroundColor: p.text,
        title: const Text('Расходы и бюджеты'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading && summary == null
          ? const Center(child: CircularProgressIndicator())
          : _error != null && summary == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Журнал расходов не открылся: $_error',
                      style: TextStyle(color: p.text),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    Text(
                      'Журнал видит траты только этого приложения. '
                      'Если тот же ключ используется в другом месте, '
                      'эти траты сюда не попадут. Баланс провайдера и '
                      'лимит ключа показаны в карточках подключений '
                      'в настройках — это не бюджет GenTech.',
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                    _section(p, 'СЕГОДНЯ И МЕСЯЦ'),
                    SettingsSectionCard(
                      palette: p,
                      children: [
                        _amountRow(
                          p,
                          'Сегодня',
                          Money.rubText(summary!.todayNano),
                          subtitle: summary!.todayReservedNano > 0 ||
                                  summary!.hasUnboundedReserve
                              ? 'В резерве: '
                                  '${Money.rubText(summary!.todayReservedNano)}'
                                  '${summary!.hasUnboundedReserve ? ' и резерв без максимума' : ''}'
                              : '',
                          strong: true,
                        ),
                        _amountRow(
                          p,
                          'Этот месяц',
                          Money.rubText(summary!.monthNano),
                          subtitle: summary!.monthReservedNano > 0
                              ? 'В резерве: '
                                  '${Money.rubText(summary!.monthReservedNano)}'
                              : '',
                          strong: true,
                        ),
                        if (summary!.unknownCount > 0)
                          _amountRow(
                            p,
                            'Цена не уточнена',
                            '${summary!.unknownCount} операц.',
                            subtitle:
                                'Провайдер сумму не сообщил — это не ноль, '
                                'в итоги выше не входит',
                          ),
                        if (summary!.preliminaryNano > 0)
                          _amountRow(
                            p,
                            'Предварительные оценки',
                            '≈ ${Money.rubText(summary!.preliminaryNano)}',
                            subtitle:
                                'Оценка каталога, не списание; в итоги '
                                'выше не входит',
                          ),
                        if (summary!.baselineTotalNano > 0 ||
                            summary!.ledgerStartedAt != null)
                          _amountRow(
                            p,
                            'До журнала',
                            Money.rubText(summary!.baselineTotalNano),
                            subtitle: summary!.ledgerStartedAt == null
                                ? 'Итог чатов до перехода на журнал'
                                : 'Итог чатов до '
                                    '${_dateText(summary!.ledgerStartedAt!)}; '
                                    'по дням задним числом не раскладывается',
                          ),
                      ],
                    ),
                    if (summary!.byProviderMonth.isNotEmpty) ...[
                      _section(p, 'МЕСЯЦ ПО ПРОВАЙДЕРАМ'),
                      SettingsSectionCard(
                        palette: p,
                        children: [
                          for (final e in (summary!.byProviderMonth.entries
                              .toList()
                            ..sort((a, b) => b.value.compareTo(a.value))))
                            _amountRow(
                              p,
                              _providerLabel(e.key),
                              Money.rubText(e.value),
                            ),
                        ],
                      ),
                    ],
                    if (summary!.byModelMonth.isNotEmpty) ...[
                      _section(p, 'МЕСЯЦ ПО МОДЕЛЯМ'),
                      SettingsSectionCard(
                        palette: p,
                        children: [
                          for (final e in (summary!.byModelMonth.entries
                              .toList()
                            ..sort((a, b) => b.value.compareTo(a.value))))
                            _amountRow(
                              p,
                              e.key.split('|').length > 1 &&
                                      e.key.split('|')[1].isNotEmpty
                                  ? e.key.split('|')[1]
                                  : 'Модель не указана',
                              Money.rubText(e.value),
                              subtitle:
                                  _providerLabel(e.key.split('|').first),
                            ),
                        ],
                      ),
                    ],
                    _section(p, 'БЮДЖЕТЫ GENTECH'),
                    SettingsSectionCard(
                      palette: p,
                      children: [
                        Text(
                          'Перед отправкой приложение складывает уже '
                          'потраченное, открытые резервы и максимум '
                          'нового действия. Максимум считается только '
                          'из цен и лимитов каталога; нет данных — '
                          'максимум честно неизвестен.',
                          style: TextStyle(color: p.muted, fontSize: 13),
                        ),
                        _budgetField(_actionController,
                            'Лимит на одно действие', 'Например, 50'),
                        _budgetField(
                            _dayController, 'Бюджет на день', 'Например, 100'),
                        _budgetField(_monthController, 'Бюджет на месяц',
                            'Например, 1000'),
                        _budgetField(
                          _auxController,
                          'Вспомогательные модели в день',
                          'Роутер научных баз и подобные',
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Строгий режим'),
                          subtitle: Text(
                            _strict
                                ? 'Действие блокируется, если лимит будет '
                                    'превышен или максимум нельзя разумно '
                                    'ограничить'
                                : 'Режим предупреждения: действие проходит, '
                                    'приложение предупреждает о лимите',
                            style: TextStyle(color: p.muted, fontSize: 12),
                          ),
                          value: _strict,
                          onChanged: (v) => setState(() => _strict = v),
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: _saveBudgets,
                          child: const Text('Сохранить бюджеты'),
                        ),
                      ],
                    ),
                    if (summary!.openReservations.isNotEmpty) ...[
                      _section(p, 'ОТКРЫТЫЕ РЕЗЕРВЫ'),
                      SettingsSectionCard(
                        palette: p,
                        children: [
                          Text(
                            'Резерв не освобождается сам при отключении '
                            'или отмене после отправки: провайдер мог '
                            'списать. Закрывайте вручную, только если '
                            'уверены, что списания не было.',
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                          for (final r in summary!.openReservations)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '${FinanceKind.label(r.kind)}'
                                '${r.modelId.isEmpty ? '' : ' · ${r.modelId}'}',
                              ),
                              subtitle: Text(
                                '${_dateText(r.createdAt)} · '
                                '${r.status == 'unknown' ? 'цена уточняется' : 'действие идёт'}'
                                '${r.maxNano == null ? ' · максимум неизвестен' : ' · до ${Money.rubText(r.maxNano!)}'}',
                                style:
                                    TextStyle(color: p.muted, fontSize: 12),
                              ),
                              trailing: TextButton(
                                onPressed: () => _closeReservation(r),
                                child: const Text('Закрыть'),
                              ),
                            ),
                        ],
                      ),
                    ],
                    _section(p, 'ОПЕРАЦИИ'),
                    SettingsSectionCard(
                      palette: p,
                      children: [
                        if (summary!.entries.isEmpty)
                          Text(
                            'Операций пока нет. Первая платная операция '
                            'появится здесь отдельной записью.',
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                        for (final e in summary!.entries)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              '${FinanceKind.label(e.kind)}'
                              '${e.modelId.isEmpty ? '' : ' · ${e.modelId}'}',
                            ),
                            subtitle: Text(
                              '${_dateText(e.createdAt)} · '
                              '${_providerLabel(e.providerId)} · '
                              '${FinanceStatus.label(e.status)}'
                              '${e.note.isEmpty ? '' : ' · ${e.note}'}',
                              style: TextStyle(color: p.muted, fontSize: 12),
                            ),
                            trailing: Text(
                              e.amountNano == null
                                  ? '—'
                                  : e.status == FinanceStatus.partial
                                      ? 'от ${Money.rubText(e.amountNano!)}'
                                      : e.status ==
                                              FinanceStatus.preliminary
                                          ? '≈ ${Money.rubText(e.amountNano!)}'
                                          : Money.rubText(e.amountNano!),
                              style: TextStyle(
                                color: p.text,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
    );
  }
}
