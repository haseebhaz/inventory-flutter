import 'package:flutter_test/flutter_test.dart';
import 'package:inventory/core/config.dart';
import 'package:inventory/core/services.dart';
import 'package:inventory/core/util.dart';
import 'package:inventory/print/render.dart';
import 'package:inventory/print/reports.dart';

void main() {
  test('urgent mark: kept apart from the base and the sent time', () {
    const o = 'SR/12/Manazir Store|URGENT|SENT@2026-12-14 09:30:00';
    expect(isUrgentOrigin(o), true);
    expect(isUrgentOrigin('SR/12/Manazir Store|SENT@2026-12-14 09:30:00'), false);
    expect(splitSent(o).$1, 'SR/12/Manazir Store');
    expect(splitSent(o).$2, '2026-12-14 09:30:00');
    expect(parseOrigin(o).$1, 12);
  });
  test('origin markers match the Windows app', () {
    expect(parseOrigin('SR/12/Shop A'), (12, 'Shop A', null));
    expect(parseOrigin('SR/12/Shop A|SENT@2026-11-29 16:05:00'), (12, 'Shop A', null));
    expect(parseOrigin('SRR/12/WH/INT/00005/R2'), (12, 'WH/INT/00005', 2));
    expect(parseOrigin('SRR/7/WH/INT/00009'), (7, 'WH/INT/00009', null));
    expect(parseOrigin('PO0001'), (null, '', null));
    expect(splitSent('SR/1/X|SENT@2026-11-29 16:05:00'), ('SR/1/X', '2026-11-29 16:05:00'));
    expect(splitSent('SR/1/X'), ('SR/1/X', null));
  });

  test('quantities format like the Windows app', () {
    expect(fmtQty(10), '10');
    expect(fmtQty(2.5), '2.5');
    expect(fmtQty(0.125), '0.125');
    expect(fmtQty(3.0004), '3');
  });

  test('cut-off and LATE', () {
    final cfg = Config(defaults());
    final (d1, after1) = cutoffInfo(cfg, DateTime(2026, 11, 29, 20, 59));
    expect(after1, false);
    expect(d1, DateTime(2026, 11, 30));
    final (d2, after2) = cutoffInfo(cfg, DateTime(2026, 11, 29, 21, 5));
    expect(after2, true);
    expect(d2, DateTime(2026, 12, 1));
    final required = toOdoo(DateTime(2026, 11, 30, 6));
    expect(isLate(cfg, toOdoo(DateTime(2026, 11, 29, 20, 0)), required), false);
    expect(isLate(cfg, toOdoo(DateTime(2026, 11, 29, 22, 0)), required), true);
  });

  test('ESC/POS text lays out columns in 48 chars', () {
    final r = printerTest('Test Co', 48);
    final bytes = escposText(r, chars: 48);
    final text = String.fromCharCodes(bytes.where((b) => b == 10 || (b >= 32 && b < 127)));
    expect(text.contains('Croissant Butter'), true);
    for (final line in text.split('\n')) {
      if (RegExp(r'^\d+ -+>\|$').hasMatch(line)) continue; // width-check rulers are long on purpose
      expect(line.length <= 60, true, reason: line);
    }
    expect(thermalBlocks(r).length, 1);
  });

  test('4 inch production sheet: 6 shops in columns, every line fits 69 chars', () {
    Src shop(int id, String name, double q) {
      final l = Line(1, {'id': 1, 'name': 'Mutti Chor Laddu Special'}, 'C1', '', 'Mutti Chor Laddu Special', 'kg', 'Indian Sweets')..requested = q;
      return Src(id, name, 'R$id', 'Accepted', '2026-12-13 00:00:00', [l]);
    }

    final ps = [
      shop(1, 'CB Quisais', 3), shop(2, 'CB Sharjah', 4), shop(3, 'Manazir Store', 120), shop(4, 'Noud Store', 7),
      shop(5, 'Town Store', 1250), shop(6, 'Yahar Store', 2),
    ];
    final r = productionSheet(ps, 'thermal_wide', '13-12-2026', 'carawan');
    expect(r.sections.first.columns.length, 9); // product, uom, 6 shops, total
    // printable text only: skip ESC / GS commands (command byte + 2 parameter bytes)
    final raw = escposText(r, chars: 69);
    final keep = <int>[];
    for (var i = 0; i < raw.length; i++) {
      if (raw[i] == 27 || raw[i] == 29) {
        i += 2;
        continue;
      }
      if (raw[i] == 10 || (raw[i] >= 32 && raw[i] < 127)) keep.add(raw[i]);
    }
    final text = String.fromCharCodes(keep);
    for (final line in text.split('\n')) {
      expect(line.length <= 69, true, reason: line);
    }
    expect(text.contains('Mnsr'), true);
  });

  test('thermal production sheet: a dashed line between products, not after the last one', () {
    Src shop(int id, String name) {
      final a = Line(1, {'id': 1, 'name': 'Fathayer Pizza'}, 'P1', '', 'Fathayer Pizza', 'EA', 'Fatayer')..requested = 5;
      final b = Line(2, {'id': 2, 'name': 'Fathayer Spinach'}, 'P2', '', 'Fathayer Spinach', 'EA', 'Fatayer')..requested = 3;
      return Src(id, name, 'R$id', 'Accepted', '2026-12-16 00:00:00', [a, b]);
    }

    for (final (fmt, chars) in [('thermal', 48), ('thermal_wide', 69)]) {
      final r = productionSheet([shop(1, 'Town Store'), shop(2, 'Yahar Store')], fmt, '16-12-2026', 'carawan');
      final raw = escposText(r, chars: chars);
      final keep = <int>[];
      for (var i = 0; i < raw.length; i++) {
        if (raw[i] == 27 || raw[i] == 29) {
          i += 2; // skip printer commands
          continue;
        }
        if (raw[i] == 10 || (raw[i] >= 32 && raw[i] < 127)) keep.add(raw[i]);
      }
      final text = String.fromCharCodes(keep);
      final dashes = text.split('\n').where((l) => l.trim() == '-' * chars).length;
      // 2 around the column header + 1 between the two products
      expect(dashes, 3, reason: fmt);
    }
    // A4 keeps its own table lines
    expect(productionSheet([shop(1, 'Town Store')], 'a4', '16-12-2026', 'c').sections.first.rowLines, false);
  });

  test('closed short per product: marker read and removed with the trip markers', () {
    const o = 'SR/12/Manazir Store|SENT@2026-12-18 08:00:00|ISSUED@2026-12-18 10:00:00|RUN=1|BAL=keep|CLOSE=45.78';
    expect(closedOf(o), {45, 78});
    expect(keepBalanceOf(o), true);
    expect(closedOf('SR/12/Manazir Store|BAL=keep'), <int>{});
    final s = stripIssue(o);
    expect(s.contains('CLOSE'), false);
    expect(s.contains('ISSUED'), false);
    expect(parseOrigin(o).$1, 12);
  });

  test('lines grouped by category, own order kept inside each category', () {
    Line l(int id, String name, String dept) => Line(id, {'id': id, 'name': name}, 'C$id', '', name, 'EA', dept);
    final out = byDepartment([l(1, 'Kunafa', 'Sweets'), l(2, 'Bread', 'Bakery'), l(3, 'Basbousa', 'Sweets'), l(4, 'Bun', 'Bakery'), l(5, 'Misc', '')]);
    expect([for (final x in out) x.name], ['Bread', 'Bun', 'Kunafa', 'Basbousa', 'Misc']);
  });

  test('picking list: no Variant column when no product has a variant; columns in order', () {
    final a = Line(1, {'id': 1, 'name': 'Plum Cake 1kg'}, 'P1', '', 'Plum Cake 1kg', 'EA', 'Healthy and Premium')..requested = 70;
    final r = pickingList([Src(1, 'CB Quisais', 'CBQ/INT/00323', 'Accepted', '2026-12-24 00:00:00', [a])], 'thermal', '24-12-2026', 'Carawan');
    expect([for (final c in r.sections.first.columns) c.label], ['Product', 'UoM', 'Demand', 'Picked', 'Tick']);
  });
}
