import 'package:sqflite/sqflite.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/database/app_database.dart';

class AssetInventoryRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<List<Map<String, Object?>>> getAssets({String query = '', bool includeInactive = false}) async {
    AuthSession.instance.requireCashierOrAdmin('Inventaris hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final where = <String>[];
    final args = <Object?>[];
    if (!includeInactive) where.add('is_active = 1');
    if (query.trim().isNotEmpty) {
      where.add('(asset_code LIKE ? OR name LIKE ? OR brand LIKE ? OR serial_number LIKE ?)');
      final term = '%${query.trim()}%';
      args.addAll([term, term, term, term]);
    }
    return db.query('assets',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'is_active DESC, name COLLATE NOCASE');
  }

  Future<Map<String, Object?>?> getAsset(int id) async {
    AuthSession.instance.requireCashierOrAdmin('Inventaris hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final rows = await db.query('assets', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<String> _nextCode(DatabaseExecutor db) async {
    final year = DateTime.now().year;
    final prefix = 'AST-$year-';
    final rows = await db.rawQuery(
      "SELECT asset_code FROM assets WHERE asset_code LIKE ? ORDER BY asset_code DESC LIMIT 1",
      ['$prefix%']);
    final last = rows.isEmpty ? 0 : int.tryParse(rows.first['asset_code'].toString().split('-').last) ?? 0;
    return '$prefix${(last + 1).toString().padLeft(4, '0')}';
  }

  Future<int> createAsset({
    required String name,
    required String category,
    required int quantity,
    required String unit,
    required int acquisitionCost,
    int residualValue = 0,
    int usefulLifeMonths = 0,
    String? acquiredAt,
    String? brand,
    String? model,
    String? serialNumber,
    String? location,
    String? conditionStatus,
    String? usageStatus,
    String? notes,
    int cashPaidNow = 0,
  }) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat menambah inventaris.');
    if (name.trim().isEmpty) throw ArgumentError('Nama inventaris wajib diisi.');
    if (quantity < 1 || acquisitionCost < 0 || residualValue < 0 ||
        residualValue > acquisitionCost || usefulLifeMonths < 0 ||
        cashPaidNow < 0 || (cashPaidNow != 0 && cashPaidNow != acquisitionCost)) {
      throw ArgumentError('Periksa jumlah, harga, nilai sisa, umur manfaat, dan pembayaran.');
    }
    final db = await _db;
    return db.transaction((txn) async {
      final code = await _nextCode(txn);
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('assets', {
        'asset_code': code, 'name': name.trim(), 'category': category.trim().isEmpty ? 'Lainnya' : category.trim(),
        'quantity': quantity, 'unit': unit.trim().isEmpty ? 'unit' : unit.trim(),
        'acquisition_cost': acquisitionCost, 'residual_value': residualValue,
        'useful_life_months': usefulLifeMonths, 'acquired_at': acquiredAt ?? now,
        'brand': brand, 'model': model, 'serial_number': serialNumber,
        'location': location, 'condition_status': conditionStatus ?? 'good',
        'usage_status': usageStatus ?? 'available', 'notes': notes,
        'created_at': now, 'updated_at': now,
      });
      await txn.insert('asset_events', {
        'asset_id': id, 'event_type': 'created', 'new_value': code,
        'notes': 'Inventaris dibuat', 'created_at': now,
      });
      if (cashPaidNow > 0) {
        await txn.insert('cash_transactions', {
          'transaction_type': 'expense',
          'category': 'Pembelian Aset',
          'description': 'Pembelian inventaris $code - ${name.trim()}',
          'amount': cashPaidNow,
          'reference_type': 'asset_acquisition',
          'reference_id': id,
          'payment_method': 'cash',
          'transaction_date': now,
          'created_at': now,
        });
      }
      return id;
    });
  }

  Future<void> updateAsset({
    required int id,
    required String name,
    required String category,
    required int quantity,
    required String unit,
    required int acquisitionCost,
    required int residualValue,
    required int usefulLifeMonths,
    String? brand,
    String? model,
    String? serialNumber,
    String? location,
    required String conditionStatus,
    required String usageStatus,
    String? notes,
  }) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat mengubah inventaris.');
    if (name.trim().isEmpty || quantity < 1 || acquisitionCost < 0 ||
        residualValue < 0 || residualValue > acquisitionCost || usefulLifeMonths < 0) {
      throw ArgumentError('Data inventaris tidak valid.');
    }
    final db = await _db;
    await db.transaction((txn) async {
      final oldRows = await txn.query('assets', where: 'id = ?', whereArgs: [id], limit: 1);
      if (oldRows.isEmpty) throw StateError('Inventaris tidak ditemukan.');
      final old = oldRows.first;
      final wasSample = (old['is_sample'] as num? ?? 0) == 1;
      final accountingValuesChanged =
          (old['acquisition_cost'] as num? ?? 0).toInt() != acquisitionCost ||
          (old['residual_value'] as num? ?? 0).toInt() != residualValue ||
          (old['useful_life_months'] as num? ?? 0).toInt() != usefulLifeMonths;
      if (!wasSample && accountingValuesChanged) {
        throw StateError(
          'Nilai perolehan, nilai sisa, dan umur manfaat aset yang sudah tercatat tidak dapat diedit langsung. Gunakan alur koreksi aset agar neraca dan riwayat akuntansi tetap konsisten.',
        );
      }
      if (old['usage_status']?.toString() != 'disposed' && usageStatus == 'disposed') {
        throw StateError('Pelepasan aset belum didukung. Status tidak diubah agar nilai aset tidak hilang dari neraca tanpa pencatatan hasil pelepasan.');
      }
      final now = DateTime.now().toIso8601String();
      final becomesReal = wasSample && acquisitionCost > 0;
      await txn.update('assets', {
        'name': name.trim(), 'category': category.trim(), 'quantity': quantity, 'unit': unit.trim(),
        'acquisition_cost': acquisitionCost, 'residual_value': residualValue,
        'useful_life_months': usefulLifeMonths, 'brand': brand, 'model': model,
        'serial_number': serialNumber, 'location': location,
        'condition_status': conditionStatus, 'usage_status': usageStatus,
        'notes': notes, 'is_sample': becomesReal ? 0 : (wasSample ? 1 : 0),
        'updated_at': now,
      }, where: 'id = ?', whereArgs: [id]);
      if ((old['acquisition_cost'] as num? ?? 0).toInt() != acquisitionCost) {
        await txn.insert('asset_events', {
          'asset_id': id,
          'event_type': becomesReal ? 'converted_to_real' : 'acquisition_cost',
          'old_value': old['acquisition_cost']?.toString() ?? '0',
          'new_value': acquisitionCost.toString(),
          'notes': becomesReal
              ? 'Data contoh dikonversi menjadi inventaris asli; identitas dan riwayat aset dipertahankan.'
              : 'Nilai perolehan inventaris diperbarui.',
          'created_at': now,
        });
      }
      for (final key in ['location', 'condition_status', 'usage_status']) {
        if ((old[key]?.toString() ?? '') != ({'location': location, 'condition_status': conditionStatus, 'usage_status': usageStatus}[key] ?? '')) {
          await txn.insert('asset_events', {
            'asset_id': id, 'event_type': key,
            'old_value': old[key]?.toString(),
            'new_value': {'location': location, 'condition_status': conditionStatus, 'usage_status': usageStatus}[key],
            'created_at': now,
          });
        }
      }
    });
  }

  Future<int> addMaintenance({
    required int assetId,
    required String maintenanceType,
    required DateTime serviceDate,
    int cost = 0,
    DateTime? nextServiceDate,
    String? notes,
    int cashPaidNow = 0,
  }) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat mencatat perawatan.');
    if (cost < 0 || cashPaidNow < 0 || cashPaidNow != cost) {
      throw ArgumentError('Biaya perawatan harus Rp0 atau dibayar lunas. Biaya yang belum dibayar belum dapat dicatat karena pencatatan utang perawatan belum tersedia.');
    }
    final db = await _db;
    return db.transaction((txn) async {
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('asset_maintenance', {
        'asset_id': assetId, 'maintenance_type': maintenanceType,
        'service_date': serviceDate.toIso8601String(),
        'cost': cost, 'next_service_date': nextServiceDate?.toIso8601String(),
        'notes': notes, 'created_at': now,
      });
      await txn.insert('asset_events', {
        'asset_id': assetId, 'event_type': 'maintenance',
        'new_value': '$maintenanceType:$cost',
        'notes': notes, 'created_at': now,
      });
      if (cashPaidNow > 0) {
        await txn.insert('cash_transactions', {
          'transaction_type': 'expense', 'category': 'Perawatan Aset',
          'description': 'Perawatan inventaris #$assetId - $maintenanceType',
          'amount': cashPaidNow, 'reference_type': 'manual_cash',
          'reference_id': id, 'payment_method': 'cash',
          'transaction_date': now, 'created_at': now,
        });
      }
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getMaintenance(int assetId) async {
    AuthSession.instance.requireCashierOrAdmin('Inventaris hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    return db.query('asset_maintenance', where: 'asset_id = ?', whereArgs: [assetId],
      orderBy: 'service_date DESC, id DESC');
  }

  Future<List<Map<String, Object?>>> getEvents(int assetId) async {
    AuthSession.instance.requireCashierOrAdmin('Inventaris hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    return db.query('asset_events', where: 'asset_id = ?', whereArgs: [assetId],
      orderBy: 'created_at DESC, id DESC');
  }

  Future<void> setActive(int id, bool active, {String? reason}) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat mengarsipkan inventaris.');
    final db = await _db;
    await db.transaction((txn) async {
      final now = DateTime.now().toIso8601String();
      await txn.update('assets', {'is_active': active ? 1 : 0, 'updated_at': now},
        where: 'id = ?', whereArgs: [id]);
      await txn.insert('asset_events', {
        'asset_id': id, 'event_type': active ? 'reactivated' : 'archived',
        'notes': reason, 'created_at': now,
      });
    });
  }

  Future<int> getSampleCount() async {
    AuthSession.instance.requireCashierOrAdmin('Inventaris hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final rows = await db.rawQuery('SELECT COUNT(*) AS total FROM assets WHERE is_sample = 1');
    return (rows.first['total'] as num?)?.toInt() ?? 0;
  }

  /// Adds a complete, zero-value workshop inventory demo once.
  /// Demo rows never create cash transactions or balance-sheet value.
  Future<int> seedExampleData() async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat memuat contoh inventaris.');
    final db = await _db;
    return db.transaction((txn) async {
      final existing = await txn.rawQuery('SELECT COUNT(*) AS total FROM assets WHERE is_sample = 1');
      if (((existing.first['total'] as num?)?.toInt() ?? 0) > 0) return 0;

      final now = DateTime.now();
      final date = (int monthsAgo) => DateTime(now.year, now.month - monthsAgo, 1).toIso8601String();
      final examples = <Map<String, Object?>>[
        {'name':'Kunci Pas Set', 'category':'Peralatan Tangan', 'brand':'Tekiro', 'model':'8-24 mm', 'quantity':1, 'unit':'set', 'location':'Lemari perkakas A', 'condition':'good', 'status':'available', 'notes':'Contoh alat tangan untuk pekerjaan umum.'},
        {'name':'Kunci Ring Set', 'category':'Peralatan Tangan', 'brand':'Tekiro', 'model':'6-24 mm', 'quantity':1, 'unit':'set', 'location':'Lemari perkakas A', 'condition':'good', 'status':'in_use', 'notes':'Contoh alat yang sedang dipakai mekanik.'},
        {'name':'Obeng Plus dan Minus', 'category':'Peralatan Tangan', 'brand':'Multipro', 'model':'Set 6 pcs', 'quantity':2, 'unit':'set', 'location':'Rak perkakas B', 'condition':'good', 'status':'available', 'notes':'Disimpan pada rak perkakas.'},
        {'name':'Tang Kombinasi', 'category':'Peralatan Tangan', 'brand':'Tekiro', 'model':'8 inch', 'quantity':2, 'unit':'unit', 'location':'Rak perkakas B', 'condition':'fair', 'status':'available', 'notes':'Contoh kondisi cukup; pantau gagang dan rahang tang.'},
        {'name':'Kunci Torsi', 'category':'Alat Ukur', 'brand':'Generic', 'model':'1/2 inch', 'quantity':1, 'unit':'unit', 'location':'Lemari alat ukur', 'condition':'good', 'status':'available', 'notes':'Simpan kembali pada kotak setelah digunakan.'},
        {'name':'Kompresor Angin', 'category':'Mesin Bengkel', 'brand':'Lakoni', 'model':'Tabung 24 liter', 'quantity':1, 'unit':'unit', 'location':'Area kompresor', 'condition':'good', 'status':'in_use', 'notes':'Contoh aset mesin bengkel.'},
        {'name':'Dongkrak Motor', 'category':'Peralatan Servis', 'brand':'Universal', 'model':'Standar hidrolik', 'quantity':1, 'unit':'unit', 'location':'Area servis 1', 'condition':'good', 'status':'available', 'notes':'Periksa kestabilan sebelum digunakan.'},
        {'name':'Standar paddock', 'category':'Peralatan Servis', 'brand':'Universal', 'model':'Belakang', 'quantity':2, 'unit':'unit', 'location':'Area servis 2', 'condition':'fair', 'status':'available', 'notes':'Contoh inventaris dengan jumlah lebih dari satu.'},
        {'name':'Battery Charger', 'category':'Peralatan Listrik', 'brand':'Motobatt', 'model':'12V', 'quantity':1, 'unit':'unit', 'location':'Meja kelistrikan', 'condition':'good', 'status':'available', 'notes':'Kabel dan konektor disimpan bersama unit.'},
        {'name':'Multimeter Digital', 'category':'Alat Ukur', 'brand':'Sanwa', 'model':'Digital', 'quantity':1, 'unit':'unit', 'location':'Lemari alat ukur', 'condition':'good', 'status':'available', 'notes':'Contoh alat ukur kelistrikan.'},
        {'name':'Kunci Roda', 'category':'Peralatan Tangan', 'brand':'Universal', 'model':'Silang', 'quantity':2, 'unit':'unit', 'location':'Rak perkakas C', 'condition':'damaged', 'status':'repair', 'notes':'Contoh kondisi rusak dan status menunggu perbaikan.'},
        {'name':'Kotak P3K', 'category':'Keselamatan Kerja', 'brand':'Umum', 'model':'Kotak dinding', 'quantity':1, 'unit':'unit', 'location':'Dinding dekat kasir', 'condition':'good', 'status':'available', 'notes':'Contoh perlengkapan keselamatan bengkel.'},
      ];

      var inserted = 0;
      for (final example in examples) {
        final code = await _nextCode(txn);
        final id = await txn.insert('assets', {
          'asset_code': code,
          'name': example['name'],
          'category': example['category'],
          'brand': example['brand'],
          'model': example['model'],
          'quantity': example['quantity'],
          'unit': example['unit'],
          'acquired_at': date(12),
          'acquisition_cost': 0,
          'residual_value': 0,
          'useful_life_months': 0,
          'location': example['location'],
          'condition_status': example['condition'],
          'usage_status': example['status'],
          'notes': example['notes'],
          'is_active': 1,
          'is_sample': 1,
          'created_at': now.toIso8601String(),
          'updated_at': now.toIso8601String(),
        });
        await txn.insert('asset_events', {
          'asset_id': id,
          'event_type': 'created',
          'new_value': code,
          'notes': 'DATA CONTOH - nilai perolehan Rp0; bukan transaksi pembelian.',
          'created_at': now.toIso8601String(),
        });
        if (example['condition'] != 'good') {
          await txn.insert('asset_events', {
            'asset_id': id,
            'event_type': 'condition_status',
            'old_value': 'good',
            'new_value': example['condition'],
            'notes': 'Contoh riwayat kondisi untuk demonstrasi.',
            'created_at': now.toIso8601String(),
          });
        }
        if (example['status'] == 'repair') {
          await txn.insert('asset_maintenance', {
            'asset_id': id,
            'maintenance_type': 'Pemeriksaan / perbaikan',
            'service_date': now.toIso8601String(),
            'cost': 0,
            'next_service_date': date(-1),
            'notes': 'Contoh jadwal tindak lanjut. Biaya Rp0 karena ini data demonstrasi.',
            'created_at': now.toIso8601String(),
          });
        }
        inserted++;
      }

      // Example maintenance history for equipment that is in regular use.
      final compressorRows = await txn.query('assets', columns: ['id'],
        where: 'is_sample = 1 AND name = ?', whereArgs: ['Kompresor Angin'], limit: 1);
      if (compressorRows.isNotEmpty) {
        await txn.insert('asset_maintenance', {
          'asset_id': compressorRows.first['id'],
          'maintenance_type': 'Pembuangan air tabung dan pemeriksaan selang',
          'service_date': date(1),
          'cost': 0,
          'next_service_date': date(-1),
          'notes': 'Contoh riwayat perawatan berkala; biaya demonstrasi Rp0.',
          'created_at': now.toIso8601String(),
        });
      }
      return inserted;
    });
  }

  Future<int> deleteSampleData() async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat menghapus data contoh.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('assets', columns: ['id'], where: 'is_sample = 1');
      if (rows.isEmpty) return 0;
      final ids = rows.map((row) => (row['id'] as num).toInt()).toList();
      final placeholders = List.filled(ids.length, '?').join(',');
      await txn.delete('asset_maintenance', where: 'asset_id IN ($placeholders)', whereArgs: ids);
      await txn.delete('asset_events', where: 'asset_id IN ($placeholders)', whereArgs: ids);
      await txn.delete('assets', where: 'is_sample = 1');
      return ids.length;
    });
  }

  Future<int> getAccumulatedDepreciation({DateTime? asOf}) async {
    AuthSession.instance.requireCashierOrAdmin('Neraca hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final rows = await db.query('assets', columns: [
      'acquisition_cost', 'residual_value', 'useful_life_months', 'acquired_at',
    ], where: "usage_status != 'disposed'");
    final date = asOf ?? DateTime.now();
    var total = 0;
    for (final row in rows) {
      final cost = (row['acquisition_cost'] as num?)?.toInt() ?? 0;
      final residual = (row['residual_value'] as num?)?.toInt() ?? 0;
      final life = (row['useful_life_months'] as num?)?.toInt() ?? 0;
      final acquired = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
      if (life <= 0 || acquired == null || !date.isAfter(acquired)) continue;
      var elapsedMonths = (date.year - acquired.year) * 12 + date.month - acquired.month;
      if (date.day < acquired.day) elapsedMonths--;
      final months = elapsedMonths.clamp(0, life);
      total += (((cost - residual) / life) * months).floor();
    }
    return total;
  }

  Future<int> getNetBookValue({DateTime? asOf}) async {
    AuthSession.instance.requireCashierOrAdmin('Neraca hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final rows = await db.query('assets', columns: [
      'acquisition_cost', 'residual_value', 'useful_life_months',
      'depreciation_method', 'acquired_at',
    ], where: "usage_status != 'disposed'");
    final date = asOf ?? DateTime.now();
    var total = 0;
    for (final row in rows) {
      final cost = (row['acquisition_cost'] as num?)?.toInt() ?? 0;
      final residual = (row['residual_value'] as num?)?.toInt() ?? 0;
      final life = (row['useful_life_months'] as num?)?.toInt() ?? 0;
      final acquired = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
      var depreciation = 0;
      if (life > 0 && acquired != null && date.isAfter(acquired)) {
        var elapsedMonths = (date.year - acquired.year) * 12 + date.month - acquired.month;
        if (date.day < acquired.day) elapsedMonths--;
        final months = elapsedMonths.clamp(0, life);
        depreciation = (((cost - residual) / life) * months).floor();
      }
      total += (cost - depreciation).clamp(residual, cost).toInt();
    }
    return total;
  }
}
