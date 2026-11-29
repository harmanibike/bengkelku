import 'package:sqflite/sqflite.dart';

import '../../../core/auth/auth_session.dart';

import '../../../core/database/app_database.dart';
import '../../../core/auth/activity_log_repository.dart';

class StockOpnameRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<List<Map<String, Object?>>> getSessions() async {
    AuthSession.instance.requireAdmin('Stok opname hanya dapat dikelola Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT s.*, COUNT(i.id) item_count,
        SUM(CASE WHEN i.counted_quantity IS NOT NULL THEN 1 ELSE 0 END) counted_count,
        SUM(CASE WHEN i.counted_quantity IS NOT NULL AND i.variance > 0 THEN i.variance ELSE 0 END) total_surplus,
        SUM(CASE WHEN i.counted_quantity IS NOT NULL AND i.variance < 0 THEN ABS(i.variance) ELSE 0 END) total_shortage,
        SUM(CASE WHEN i.counted_quantity IS NOT NULL AND i.variance != 0 THEN 1 ELSE 0 END) changed_count
      FROM stock_opname_sessions s
      LEFT JOIN stock_opname_items i ON i.session_id=s.id
      GROUP BY s.id ORDER BY s.id DESC
    ''');
  }

  Future<int> createSession() async {
    AuthSession.instance.requireAdmin('Stok opname hanya dapat dikelola Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final id = await txn.insert('stock_opname_sessions', {
        'opname_number': 'OPN-${DateTime.now().millisecondsSinceEpoch}',
        'status': 'draft',
        'created_at': DateTime.now().toIso8601String(),
      });
      await txn.execute('''
        INSERT INTO stock_opname_items
          (session_id,product_id,variant_id,product_name,sku,unit,system_quantity,
           package_tracking_enabled,package_size,package_unit_name,base_unit_name,
           system_sealed_package_count,system_opened_package_quantity)
        SELECT ?,p.id,NULL,p.name,p.sku,
          CASE WHEN p.package_tracking_enabled=1 THEN COALESCE(p.base_unit_name,p.unit) ELSE p.unit END,
          p.stock,COALESCE(p.package_tracking_enabled,0),COALESCE(p.package_size,0),
          p.package_unit_name,p.base_unit_name,
          COALESCE(pc.sealed_count,0),COALESCE(pc.opened_quantity,0)
        FROM products p
        LEFT JOIN (
          SELECT product_id,
            SUM(CASE WHEN status='sealed' THEN 1 ELSE 0 END) AS sealed_count,
            SUM(CASE WHEN status='open' THEN quantity_remaining ELSE 0 END) AS opened_quantity,
            SUM(quantity_remaining) AS physical_quantity
          FROM product_package_containers GROUP BY product_id
        ) pc ON pc.product_id=p.id
        WHERE p.is_active=1 AND p.track_stock=1
        UNION ALL
        SELECT ?,p.id,v.id,p.name || ' - ' || v.name,
          COALESCE(v.sku,p.sku),p.unit,v.stock,0,0,NULL,NULL,0,0
        FROM product_variants v
        JOIN products p ON p.id=v.product_id
        WHERE p.is_active=1 AND v.is_active=1 AND v.track_stock=1
        ORDER BY 4 COLLATE NOCASE
      ''', [id,id]);
      final inconsistent = await txn.rawQuery('''
        SELECT p.name,p.stock,COALESCE(pc.physical_quantity,0) AS physical_quantity
        FROM products p
        LEFT JOIN (
          SELECT product_id,SUM(quantity_remaining) AS physical_quantity
          FROM product_package_containers GROUP BY product_id
        ) pc ON pc.product_id=p.id
        WHERE p.is_active=1 AND p.track_stock=1 AND p.package_tracking_enabled=1
          AND COALESCE(pc.physical_quantity,0) != p.stock
      ''');
      if (inconsistent.isNotEmpty) {
        final item = inconsistent.first;
        throw StateError('Stok kemasan ${item['name']} tidak sinkron: fisik ${item['physical_quantity']}, sistem ${item['stock']}. Rekonsiliasi dahulu sebelum membuat sesi opname.');
      }
      final count = Sqflite.firstIntValue(await txn.rawQuery(
        'SELECT COUNT(*) FROM stock_opname_items WHERE session_id=?', [id])) ?? 0;
      if (count == 0) throw StateError('Tidak ada produk aktif yang melacak stok.');
      await ActivityLogRepository.record(
        txn,
        action: 'stock_opname_created',
        description: 'Membuat sesi stok opname dengan $count produk.',
        entityType: 'stock_opname',
        entityId: id,
      );
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getItems(int id) async {
    AuthSession.instance.requireAdmin('Stok opname hanya dapat dikelola Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT i.*, COALESCE(v.barcode,p.barcode) AS barcode
      FROM stock_opname_items i
      LEFT JOIN products p ON p.id=i.product_id
      LEFT JOIN product_variants v ON v.id=i.variant_id
      WHERE i.session_id=?
      ORDER BY i.product_name COLLATE NOCASE
    ''', [id]);
  }

  Future<void> setCount(
    int itemId,
    int quantity, {
    int? sealedPackageCount,
    int? openedPackageQuantity,
  }) async {
    AuthSession.instance.requireAdmin('Stok opname hanya dapat dikelola Admin.');
    if (quantity < 0) throw ArgumentError('Jumlah fisik tidak boleh negatif.');
    if (sealedPackageCount != null && sealedPackageCount < 0 ||
        openedPackageQuantity != null && openedPackageQuantity < 0) {
      throw ArgumentError('Jumlah kemasan fisik tidak boleh negatif.');
    }
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT i.system_quantity,i.package_tracking_enabled,i.package_size,s.status
        FROM stock_opname_items i
        JOIN stock_opname_sessions s ON s.id=i.session_id WHERE i.id=?
      ''', [itemId]);
      if (rows.isEmpty || rows.first['status'] != 'draft') {
        throw StateError('Sesi opname tidak ditemukan atau sudah diterapkan.');
      }
      final tracked = (rows.first['package_tracking_enabled'] as num?)?.toInt() == 1;
      var finalQuantity = quantity;
      if (tracked) {
        if (sealedPackageCount == null || openedPackageQuantity == null) {
          throw ArgumentError('Isi jumlah kemasan utuh dan isi kemasan terbuka.');
        }
        final size = (rows.first['package_size'] as num?)?.toInt() ?? 0;
        if (size <= 0) throw StateError('Ukuran kemasan tidak valid.');
        finalQuantity = sealedPackageCount * size + openedPackageQuantity;
        if (finalQuantity != quantity) {
          throw ArgumentError('Total fisik kemasan tidak cocok dengan jumlah satuan dasar.');
        }
      }
      final system = rows.first['system_quantity'] as int? ?? 0;
      await txn.update('stock_opname_items', {
        'counted_quantity': finalQuantity,
        'variance': finalQuantity-system,
        'counted_sealed_package_count': sealedPackageCount,
        'counted_opened_package_quantity': openedPackageQuantity,
        'counted_at': DateTime.now().toIso8601String(),
      }, where: 'id=?', whereArgs: [itemId]);
    });
  }

  Future<void> deleteDraft(int sessionId) async {
    AuthSession.instance.requireAdmin('Stok opname hanya dapat dikelola Admin.');
    final db = await _db;
    await db.transaction((txn) async {
      final sessions = await txn.query('stock_opname_sessions',
        where: 'id=?', whereArgs: [sessionId], limit: 1);
      if (sessions.isEmpty || sessions.first['status'] != 'draft') {
        throw StateError('Hanya sesi draft yang boleh dibatalkan.');
      }
      await txn.delete('stock_opname_items',
        where: 'session_id=?', whereArgs: [sessionId]);
      await txn.delete('stock_opname_sessions',
        where: 'id=?', whereArgs: [sessionId]);
      await ActivityLogRepository.record(txn,
        action: 'stock_opname_cancelled',
        description: 'Membatalkan sesi stok opname ${sessions.first['opname_number']}.',
        entityType: 'stock_opname', entityId: sessionId);
    });
  }

  Future<void> _reconcilePackageContainers(
    Transaction txn, {
    required int productId,
    required int packageSize,
    required int targetSealedCount,
    required int targetOpenedQuantity,
    required int stockBefore,
    required int stockAfter,
    required int referenceId,
    required String createdAt,
  }) async {
    final sealed = await txn.query('product_package_containers',
      where: "product_id=? AND status='sealed' AND quantity_remaining>0",
      whereArgs: [productId], orderBy: 'id ASC');
    var sealedCount = sealed.length;
    if (sealedCount > targetSealedCount) {
      for (final container in sealed.reversed) {
        if (sealedCount <= targetSealedCount) break;
        await txn.update('product_package_containers', {
          'status': 'empty', 'quantity_remaining': 0, 'updated_at': createdAt,
        }, where: 'id=?', whereArgs: [container['id']]);
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': container['id'],
          'event_type': 'stock_opname_sealed_out', 'quantity': packageSize,
          'stock_before': stockBefore, 'stock_after': stockAfter,
          'reference_type': 'stock_opname', 'reference_id': referenceId,
          'created_at': createdAt,
        });
        sealedCount--;
      }
    } else if (sealedCount < targetSealedCount) {
      while (sealedCount < targetSealedCount) {
        final id = await txn.insert('product_package_containers', {
          'product_id': productId, 'package_size': packageSize,
          'quantity_remaining': packageSize, 'status': 'sealed',
          'created_at': createdAt, 'updated_at': createdAt,
        });
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': id,
          'event_type': 'stock_opname_sealed_in', 'quantity': packageSize,
          'stock_before': stockBefore, 'stock_after': stockAfter,
          'reference_type': 'stock_opname', 'reference_id': referenceId,
          'created_at': createdAt,
        });
        sealedCount++;
      }
    }

    final opened = await txn.query('product_package_containers',
      where: "product_id=? AND status='open' AND quantity_remaining>0",
      whereArgs: [productId], orderBy: 'id ASC');
    var openedTotal = opened.fold<int>(0, (sum, row) =>
      sum + ((row['quantity_remaining'] as num?)?.toInt() ?? 0));
    if (openedTotal > targetOpenedQuantity) {
      var remove = openedTotal - targetOpenedQuantity;
      for (final container in opened.reversed) {
        if (remove <= 0) break;
        final available = (container['quantity_remaining'] as num?)?.toInt() ?? 0;
        final take = available < remove ? available : remove;
        final left = available - take;
        await txn.update('product_package_containers', {
          'quantity_remaining': left, 'status': left == 0 ? 'empty' : 'open',
          'updated_at': createdAt,
        }, where: 'id=?', whereArgs: [container['id']]);
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': container['id'],
          'event_type': 'stock_opname_opened_out', 'quantity': take,
          'stock_before': stockBefore, 'stock_after': stockAfter,
          'reference_type': 'stock_opname', 'reference_id': referenceId,
          'created_at': createdAt,
        });
        remove -= take;
      }
    } else if (openedTotal < targetOpenedQuantity) {
      var add = targetOpenedQuantity - openedTotal;
      for (final container in opened) {
        if (add <= 0) break;
        final available = (container['quantity_remaining'] as num?)?.toInt() ?? 0;
        final capacity = packageSize - available;
        final put = capacity < add ? capacity : add;
        if (put <= 0) continue;
        await txn.update('product_package_containers', {
          'quantity_remaining': available + put, 'updated_at': createdAt,
        }, where: 'id=?', whereArgs: [container['id']]);
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': container['id'],
          'event_type': 'stock_opname_opened_in', 'quantity': put,
          'stock_before': stockBefore, 'stock_after': stockAfter,
          'reference_type': 'stock_opname', 'reference_id': referenceId,
          'created_at': createdAt,
        });
        add -= put;
      }
      while (add > 0) {
        final put = add < packageSize ? add : packageSize;
        final id = await txn.insert('product_package_containers', {
          'product_id': productId, 'package_size': packageSize,
          'quantity_remaining': put, 'status': 'open',
          'opened_at': createdAt, 'created_at': createdAt, 'updated_at': createdAt,
        });
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': id,
          'event_type': 'stock_opname_opened_in', 'quantity': put,
          'stock_before': stockBefore, 'stock_after': stockAfter,
          'reference_type': 'stock_opname', 'reference_id': referenceId,
          'created_at': createdAt,
        });
        add -= put;
      }
    }
    final finalLedger = await txn.rawQuery(
      'SELECT COALESCE(SUM(quantity_remaining),0) AS total FROM product_package_containers WHERE product_id=?',
      [productId]);
    final total = (finalLedger.first['total'] as num?)?.toInt() ?? 0;
    if (total != stockAfter) {
      throw StateError('Rekonsiliasi kemasan menghasilkan $total, seharusnya $stockAfter.');
    }
  }

  Future<void> applySession(int sessionId) async {
    AuthSession.instance.requireAdmin('Stok opname hanya dapat dikelola Admin.');
    final db = await _db;
    await db.transaction((txn) async {
      final sessions = await txn.query('stock_opname_sessions',
        where: 'id=?', whereArgs: [sessionId], limit: 1);
      if (sessions.isEmpty || sessions.first['status'] != 'draft') {
        throw StateError('Sesi opname tidak tersedia atau sudah diterapkan.');
      }
      final items = await txn.query('stock_opname_items',
        where: 'session_id=?', whereArgs: [sessionId]);
      if (items.isEmpty || items.any((i) => i['counted_quantity'] == null)) {
        throw StateError('Hitung semua produk sebelum menerapkan hasil opname.');
      }
      final now = DateTime.now().toIso8601String();
      for (final item in items) {
        final pid = item['product_id'] as int?;
        final variantId = item['variant_id'] as int?;
        if (pid == null) continue;

        final isVariant = variantId != null;
        final stockTable = isVariant ? 'product_variants' : 'products';
        final stockRows = await txn.query(
          stockTable,
          columns: isVariant
              ? ['stock','purchase_price','track_stock','product_id']
              : ['stock','purchase_price','track_stock','package_tracking_enabled'],
          where: 'id=?',
          whereArgs: [isVariant ? variantId : pid],
          limit: 1,
        );
        if (stockRows.isEmpty || (stockRows.first['track_stock'] as int? ?? 1) != 1) {
          throw StateError('Produk/varian ${item['product_name']} tidak lagi melacak stok.');
        }
        final packageTracked = !isVariant &&
            (stockRows.first['package_tracking_enabled'] as num?)?.toInt() == 1;
        final before = stockRows.first['stock'] as int? ?? 0;
        final snapshotStock = item['system_quantity'] as int? ?? 0;
        if (before != snapshotStock) {
          throw StateError('Stok ${item['product_name']} berubah sejak sesi dibuat (awal $snapshotStock, sekarang $before). Buat sesi opname baru agar transaksi selama penghitungan tidak tertimpa.');
        }
        final counted = item['counted_quantity'] as int;
        final delta = counted-before;
        if (packageTracked) {
          final packageSize = (item['package_size'] as num?)?.toInt() ?? 0;
          final countedSealed = item['counted_sealed_package_count'] as int?;
          final countedOpened = item['counted_opened_package_quantity'] as int?;
          if (packageSize <= 0 || countedSealed == null || countedOpened == null ||
              counted < 0 || counted != countedSealed * packageSize + countedOpened) {
            throw StateError('Hitungan kemasan untuk ${item['product_name']} belum lengkap atau tidak valid.');
          }
          final ledger = await txn.rawQuery('''
            SELECT
              COALESCE(SUM(CASE WHEN status='sealed' THEN 1 ELSE 0 END),0) AS sealed_count,
              COALESCE(SUM(CASE WHEN status='open' THEN quantity_remaining ELSE 0 END),0) AS opened_quantity,
              COALESCE(SUM(quantity_remaining),0) AS physical_quantity
            FROM product_package_containers WHERE product_id=?
          ''', [pid]);
          final sealedNow = (ledger.first['sealed_count'] as num?)?.toInt() ?? 0;
          final openedNow = (ledger.first['opened_quantity'] as num?)?.toInt() ?? 0;
          final physicalNow = (ledger.first['physical_quantity'] as num?)?.toInt() ?? 0;
          if (physicalNow != before ||
              sealedNow != (item['system_sealed_package_count'] as num?)?.toInt() ||
              openedNow != (item['system_opened_package_quantity'] as num?)?.toInt()) {
            throw StateError('Komposisi kemasan ${item['product_name']} berubah sejak sesi dibuat. Buat sesi opname baru.');
          }
          await _reconcilePackageContainers(
            txn,
            productId: pid,
            packageSize: packageSize,
            targetSealedCount: countedSealed,
            targetOpenedQuantity: countedOpened,
            stockBefore: before,
            stockAfter: counted,
            referenceId: sessionId,
            createdAt: now,
          );
        }
        if (delta == 0) {
          if (packageTracked) {
            await txn.update('products', {'updated_at': now}, where: 'id=?', whereArgs: [pid]);
          }
          continue;
        }

        if (delta > 0) {
          final costRows = await txn.rawQuery('''
            SELECT
              CASE WHEN SUM(quantity_remaining)>0
                THEN CAST(SUM(quantity_remaining * unit_cost) / SUM(quantity_remaining) AS INTEGER)
                ELSE ?
              END AS average_cost
            FROM inventory_cost_batches
            WHERE ${isVariant ? 'variant_id=?' : 'product_id=? AND variant_id IS NULL'} AND quantity_remaining>0
          ''', [stockRows.first['purchase_price'] as int? ?? 0, isVariant ? variantId : pid]);
          final averageCost = costRows.first['average_cost'] as int? ?? 0;
          await txn.insert('inventory_cost_batches', {
            'product_id': pid,
            'variant_id': variantId,
            'batch_code': isVariant ? 'OPN-$sessionId-V$variantId' : 'OPN-$sessionId-$pid',
            'quantity_received': delta,
            'quantity_remaining': delta,
            'unit_cost': averageCost,
            'received_at': now,
            'notes': 'Penyesuaian stok opname; biaya berdasarkan rata-rata batch tersisa (atau harga beli saat ini jika tidak ada saldo batch).',
          });
        } else {
          var remaining = -delta;
          final batches = await txn.query(
            'inventory_cost_batches',
            where: isVariant
                ? 'variant_id=? AND quantity_remaining>0'
                : 'product_id=? AND variant_id IS NULL AND quantity_remaining>0',
            whereArgs: [isVariant ? variantId : pid],
            orderBy: 'received_at ASC,id ASC',
          );
          for (final batch in batches) {
            if (remaining == 0) break;
            final available = batch['quantity_remaining'] as int? ?? 0;
            final take = available < remaining ? available : remaining;
            if (take <= 0) continue;
            await txn.update(
              'inventory_cost_batches',
              {'quantity_remaining': available-take},
              where: 'id=?',
              whereArgs: [batch['id']],
            );
            remaining -= take;
          }
          if (remaining > 0) {
            throw StateError('Saldo batch biaya ${item['product_name']} tidak cukup. Penyesuaian dibatalkan agar nilai persediaan tetap konsisten.');
          }
        }

        await txn.update(
          stockTable,
          {'stock': counted,'updated_at': now},
          where: 'id=?',
          whereArgs: [isVariant ? variantId : pid],
        );
        await txn.insert('stock_movements', {
          'product_id': pid,
          'variant_id': variantId,
          'movement_type': delta > 0 ? 'in' : 'out',
          'quantity': delta.abs(),
          'stock_before': before,
          'stock_after': counted,
          'reference_type': 'stock_opname',
          'reference_id': sessionId,
          'notes': 'Penyesuaian hasil stok opname ${sessions.first['opname_number']}',
        });
      }
      await txn.update('stock_opname_sessions',
        {'status':'applied','applied_at':now},
        where:'id=?',whereArgs:[sessionId]);
      final changedCount = items.where((item) =>
        (item['counted_quantity'] as int? ?? item['system_quantity'] as int? ?? 0) !=
        (item['system_quantity'] as int? ?? 0)).length;
      await ActivityLogRepository.record(
        txn,
        action: 'stock_opname_applied',
        description: 'Menerapkan stok opname ${sessions.first['opname_number']} dengan $changedCount produk mengalami perubahan stok.',
        entityType: 'stock_opname',
        entityId: sessionId,
      );
    });
  }
}
