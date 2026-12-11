import 'dart:math' as math;

/// A dashboard card footprint in half steps.
///
/// [columns] is the card's width measured in the two-column bento grid, so
/// `1` is half the row and `2` is the whole row; `rows` is a height multiplier.
/// Whole numbers keep the five old presets (`1x1` … `2x3`), and decimal values
/// such as `1.5x1.5` or `1x2.5` are valid too, so a card can sit between two
/// presets.
class BentoSize {
  final double columns;
  final double rows;

  const BentoSize(this.columns, this.rows);

  static const double minColumns = 0.5;
  static const double minRows = 0.5;

  /// The smallest card is a quarter row wide; the largest is a full row.
  static const double maxColumns = 2.0;

  /// Three `2x3` cards is the tallest layout the dashboard allows.
  static const double maxRows = 3.0;

  /// The five whole-number presets, smallest first.
  static const List<BentoSize> presets = [
    BentoSize(1, 1),
    BentoSize(1, 2),
    BentoSize(2, 1),
    BentoSize(2, 2),
    BentoSize(2, 3),
  ];

  /// `1.0` → `1`, `1.5` → `1.5`: a stable id for storage.
  static String format(double value) {
    if (value == value.roundToDouble()) return value.round().toString();
    final text = value.toStringAsFixed(2);
    return text
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  String get id => '${format(columns)}x${format(rows)}';

  /// Parses `1x2` or `1.5x2.5`. Returns null for anything outside the limits,
  /// so a corrupt stored value falls back to a real card instead of a broken
  /// layout.
  static BentoSize? tryParse(String? raw) {
    if (raw == null) return null;
    final parts = raw.toLowerCase().split('x');
    if (parts.length != 2) return null;
    final columns = double.tryParse(parts[0].trim());
    final rows = double.tryParse(parts[1].trim());
    if (columns == null || rows == null) return null;
    if (columns.isNaN || rows.isNaN) return null;
    if (columns < minColumns || columns > maxColumns) return null;
    if (rows < minRows || rows > maxRows) return null;
    return BentoSize(columns, rows);
  }

  static BentoSize parse(String? raw) => tryParse(raw) ?? const BentoSize(1, 1);

  /// The pixel width of the card in a row of [fullWidth] that holds two columns
  /// separated by [gap]. `columns = 1` is half the row, `2` is all of it.
  double width(double fullWidth, double gap) {
    final raw = (fullWidth + gap) * columns / 2 - gap;
    return raw < 48 ? 48 : raw;
  }

  /// Height breakpoints, interpolated so a decimal row count gets a height
  /// between the two presets it sits between.
  static const List<(double, double)> _heightStops = [
    (0.5, 120),
    (1, 158),
    (2, 264),
    (3, 396),
  ];

  double get minHeight {
    if (rows <= _heightStops.first.$1) return _heightStops.first.$2;
    if (rows >= _heightStops.last.$1) return _heightStops.last.$2;
    for (var i = 0; i < _heightStops.length - 1; i++) {
      final (low, lowHeight) = _heightStops[i];
      final (high, highHeight) = _heightStops[i + 1];
      if (rows >= low && rows <= high) {
        final t = (rows - low) / (high - low);
        return lowHeight + (highHeight - lowHeight) * t;
      }
    }
    return 158;
  }

  /// Half-row cards cannot fit a row of four tools, so they use two columns.
  bool get compact => columns <= 1.0;

  /// How many tool tiles the card can show without crowding them: a bigger
  /// card shows more tools and larger labels.
  int get toolSlots {
    final area = columns * rows;
    if (area >= 4) return 8;
    if (area >= 2.5) return 6;
    if (area >= 1.5) return 4;
    return 4;
  }

  /// Tool-tile icon size in pixels, scaled with the card.
  double get toolIconSize => math.min(30, 14 + 6 * columns + 2 * rows);

  /// Tool-tile label size in pixels, scaled with the card.
  double get toolLabelSize => math.min(13, 8 + 1.4 * columns + 0.6 * rows);

  @override
  bool operator ==(Object other) =>
      other is BentoSize && other.columns == columns && other.rows == rows;

  @override
  int get hashCode => Object.hash(columns, rows);

  @override
  String toString() => id;
}
