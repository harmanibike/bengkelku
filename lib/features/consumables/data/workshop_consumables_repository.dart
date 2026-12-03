import 'package:sqflite/sqflite.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/database/app_database.dart';

/// Stok BHP hanya untuk kontrol pemakaian. Pembelian langsung menjadi
/// biaya operasional; pemakaian tidak membuat biaya/HPP service tambahan.
class WorkshopConsumablesRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<List<Map<String, Object?>>> getItems({String query = '', bool includeInactive = false}) async {
    AuthSession.instance.requireCashierOrAdmin('Bahan habis pakai hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final where = <String>[];
    final args = <Object?>[];
    if (!includeInactive) where.add('is_active = 1');
    if (query.trim().isNotEmpty) {
      where.add('name LIKE ?');
      args.add('%${query.trim()}%');
    }
    return db.query('workshop_consumables',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'is_active DESC, name COLLATE NOCASE');
  }

  Future<int> createItem({required String name, required String unit, double minimumStock = 0}) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat menambah bahan habis pakai.');
    if (name.trim().isEmpty || unit.trim().isEmpty || minimumStock < 0) {
      throw ArgumentError('Nama, satuan, dan stok minimum harus valid.');
    }
    final db = await _db;
    final now = DateTime.now().toIso8601String();
    return db.insert('workshop_consumables', {
      'name': name.trim(), 'unit': unit.trim(), 'minimum_stock': minimumStock,
      'created_at': now, 'updated_at': now,
    });
  }

  Future<void> purchaseStock({
    required int itemId,
    required double quantity,
    required int totalCost,
    required String paymentMethod,
    String? notes,
  }) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat mencatat pembelian bahan habis pakai.');
    if (quantity <= 0 || totalCost <= 0 || !{'cash', 'bank_transfer'}.contains(paymentMethod)) {
      throw ArgumentError('Jumlah, total pembelian, atau metode pembayaran tidak valid.');
    }
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query('workshop_consumables',
        where: 'id = ? AND is_active = 1', whereArgs: [itemId], limit: 1);
      if (rows.isEmpty) throw StateError('Bahan habis pakai tidak ditemukan atau sudah diarsipkan.');
      final item = rows.first;
      final before = (item['stock'] as num).toDouble();
      final after = before + quantity;
      final now = DateTime.now().toIso8601String();
      final eventId = await txn.insert('workshop_consumable_events', {
        'consumable_id': itemId, 'event_type': 'purchase', 'quantity': quantity,
        'stock_before': before, 'stock_after': after, 'purchase_cost': totalCost,
        'payment_method': paymentMethod, 'notes': notes, 'created_at': now,
      });
      await txn.update('workshop_consumables', {'stock': after, 'updated_at': now},
        where: 'id = ?', whereArgs: [itemId]);
      // Satu pencatatan biaya saat pembelian. Pemakaian nanti tidak dibebankan lagi.
      await txn.insert('cash_transactions', {
        'transaction_type': 'expense',
        'category': 'Bahan Habis Pakai',
        'description': 'Pembelian ${item['name']} ($quantity ${item['unit']})',
        'amount': totalCost,
        'reference_type': 'manual_cash',
        'reference_id': eventId,
        'payment_method': paymentMethod,
        'transaction_date': now,
        'created_at': now,
      });
    });
  }

  Future<void> useStock({required int itemId, required double quantity, String? notes}) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat mencatat pemakaian bahan habis pakai.');
    if (quantity <= 0) throw ArgumentError('Jumlah pemakaian harus lebih dari nol.');
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query('workshop_consumables',
        where: 'id = ? AND is_active = 1', whereArgs: [itemId], limit: 1);
      if (rows.isEmpty) throw StateError('Bahan habis pakai tidak ditemukan atau sudah diarsipkan.');
      final item = rows.first;
      final before = (item['stock'] as num).toDouble();
      if (quantity > before) throw StateError('Stok tidak cukup. Stok tersedia: $before ${item['unit']}.');
      final after = before - quantity;
      final now = DateTime.now().toIso8601String();
      await txn.insert('workshop_consumable_events', {
        'consumable_id': itemId, 'event_type': 'usage', 'quantity': quantity,
        'stock_before': before, 'stock_after': after, 'notes': notes,
        'created_at': now,
      });
      await txn.update('workshop_consumables', {'stock': after, 'updated_at': now},
        where: 'id = ?', whereArgs: [itemId]);
      // Sengaja tidak membuat cash_transactions atau biaya HPP service.
    });
  }

  Future<List<Map<String, Object?>>> getHistory(int itemId) async {
    AuthSession.instance.requireCashierOrAdmin('Riwayat bahan habis pakai hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    return db.rawQuery('''
      SELECT e.*, c.name, c.unit
      FROM workshop_consumable_events e
      JOIN workshop_consumables c ON c.id = e.consumable_id
      WHERE e.consumable_id = ?
      ORDER BY e.created_at DESC, e.id DESC
    ''', [itemId]);
  }

  Future<void> setActive(int itemId, bool active) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat mengarsipkan bahan habis pakai.');
    final db = await _db;
    await db.update('workshop_consumables', {
      'is_active': active ? 1 : 0,
      'updated_at': DateTime.now().toIso8601String(),
    }, where: 'id = ?', whereArgs: [itemId]);
  }
}
