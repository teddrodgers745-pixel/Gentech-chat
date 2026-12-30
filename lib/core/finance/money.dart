// Copyright (c) 2026 Minkail. All rights reserved.

/// Деньги финансового журнала: целые нано-рубли (1 ₽ = 1 000 000 000).
///
/// Накопления журнала НЕ используют double: суммы провайдера вида
/// 0.86105448 ₽ в double не представимы точно, и итог месяца из
/// сотен операций плыл бы. Десятичная строка провайдера разбирается
/// точно в целое; исходная строка сохраняется в записи журнала
/// отдельно (raw_amount) и не теряется при округлении за 9-м знаком.
abstract final class Money {
  static const int nanoPerUnit = 1000000000;

  /// Точный разбор десятичной строки в нано-единицы.
  ///
  /// Принимает '12', '12.34', '12,34', '.5', '1e-7', '-0.001'.
  /// Дробная часть длиннее 9 знаков округляется half-up по модулю
  /// (исходная строка при этом хранится в журнале как есть).
  /// null — строка не число либо сумма не влезает в 64-битное целое
  /// нано-единиц (больше ~9,2 млрд единиц валюты).
  static int? parseDecimalToNano(String raw) {
    var s = raw.trim().replaceAll(' ', '').replaceAll(',', '.');
    if (s.isEmpty) return null;
    var negative = false;
    if (s.startsWith('-') || s.startsWith('+')) {
      negative = s.startsWith('-');
      s = s.substring(1);
    }
    var exponent = 0;
    final eIndex = s.indexOf(RegExp('[eE]'));
    if (eIndex >= 0) {
      final expPart = int.tryParse(s.substring(eIndex + 1));
      if (expPart == null) return null;
      exponent = expPart;
      s = s.substring(0, eIndex);
    }
    final dot = s.indexOf('.');
    final intPart = dot < 0 ? s : s.substring(0, dot);
    final fracPart = dot < 0 ? '' : s.substring(dot + 1);
    if (intPart.isEmpty && fracPart.isEmpty) return null;
    if (intPart.isNotEmpty && int.tryParse(intPart) == null) return null;
    if (fracPart.isNotEmpty && int.tryParse(fracPart) == null) return null;

    // Мантисса как целое + десятичный сдвиг: значение =
    // mantissa * 10^(exponent - fracDigits), нано = значение * 10^9.
    final digits = '${intPart.isEmpty ? '0' : intPart}$fracPart'
        .replaceFirst(RegExp(r'^0+(?=\d)'), '');
    var mantissa = BigInt.parse(digits.isEmpty ? '0' : digits);
    final shift = exponent - fracPart.length + 9;
    if (shift >= 0) {
      mantissa *= BigInt.from(10).pow(shift);
    } else {
      final divisor = BigInt.from(10).pow(-shift);
      final quotient = mantissa ~/ divisor;
      final remainder = mantissa - quotient * divisor;
      mantissa =
          remainder * BigInt.two >= divisor ? quotient + BigInt.one : quotient;
    }
    if (negative) mantissa = -mantissa;
    if (!mantissa.isValidInt) return null;
    return mantissa.toInt();
  }

  /// Число провайдера (JSON num) в нано-единицы. Разбор идёт через
  /// кратчайшую десятичную запись double (toString), а не через
  /// умножение double на 1e9: 0.86105448 остаётся 861054480, а не
  /// 861054479.999… с усечением.
  static int? nanoFromNum(num? value) {
    if (value == null || !value.isFinite) return null;
    return parseDecimalToNano(value.toString());
  }

  /// Исходная десятичная строка суммы провайдера для журнала.
  static String rawOfNum(num? value) =>
      value == null || !value.isFinite ? '' : value.toString();

  /// Текст суммы без валюты по политике L10-money-format, но точной
  /// целочисленной арифметикой: от 0,01 — два знака, меньше — до
  /// четырёх без хвостовых нулей, округление в ноль — '< 0,0001',
  /// фактический ноль — '0,00'.
  static String amountText(int nano) {
    if (nano == 0) return '0,00';
    final negative = nano < 0;
    final abs = negative ? -nano : nano;
    final sign = negative ? '-' : '';
    // Единицы 0,0001 ₽ = 100 000 нано.
    if (abs >= nanoPerUnit ~/ 100) {
      // Два знака, half-up: копейки = round(nano / 10^7).
      final kopecks = (abs + 5000000) ~/ 10000000;
      final whole = kopecks ~/ 100;
      final frac = (kopecks % 100).toString().padLeft(2, '0');
      return '$sign$whole,$frac';
    }
    final tenThousandths = (abs + 50000) ~/ 100000;
    if (tenThousandths == 0) return '$sign< 0,0001';
    var frac = tenThousandths.toString().padLeft(4, '0');
    frac = frac.replaceFirst(RegExp(r'0+$'), '');
    return '${sign}0,$frac';
  }

  /// Сумма с рублём: '12,34 ₽'.
  static String rubText(int nano) => '${amountText(nano)} ₽';

  /// Ввод пользователя в настройках бюджета: '100', '100,50' → нано.
  /// Пустая строка — лимит не задан (null), мусор — тоже null, но
  /// вызывающий отличает пустое поле от нечислового по исходной строке.
  static int? parseUserAmount(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final nano = parseDecimalToNano(s);
    if (nano == null || nano < 0) return null;
    return nano;
  }

  /// Нано → строка для поля ввода бюджета без хвостовых нулей.
  static String inputText(int? nano) {
    if (nano == null) return '';
    final whole = nano ~/ nanoPerUnit;
    var frac = (nano % nanoPerUnit).toString().padLeft(9, '0');
    frac = frac.replaceFirst(RegExp(r'0+$'), '');
    return frac.isEmpty ? '$whole' : '$whole,$frac';
  }
}
