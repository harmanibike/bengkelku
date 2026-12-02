import 'package:sqflite/sqflite.dart';

/// Mutates package containers only inside the caller's existing DB transaction.
/// products.stock remains the canonical base-unit balance.
class ProductPackageAllocationRepository {
  static Future<void> consumeForSale(
    Transaction txn, {
    required int productId,
    required int saleId,
    required int saleItemId,
    required int quantity,
    required int stockBefore,
    required String createdAt,
  }) async {
    final products = await txn.query('products',
      columns: ['package_tracking_enabled', 'package_size'],
      where: 'id = ?', whereArgs: [productId], limit: 1);
    if (products.isEmpty ||
        (products.first['package_tracking_enabled'] as int? ?? 0) != 1) return;

    final packageSize = products.first['package_size'] as int? ?? 0;
    if (packageSize <= 0) throw StateError('Ukuran kemasan produk tidak valid.');
    final totals = await txn.rawQuery(
      'SELECT COALESCE(SUM(quantity_remaining), 0) AS total FROM product_package_containers WHERE product_id = ?',
      [productId]);
    final physical = (totals.first['total'] as num?)?.toInt() ?? 0;
    if (physical != stockBefore) {
      throw StateError('Stok kemasan tidak sinkron dengan stok sistem ($physical/$stockBefore). Lakukan rekonsiliasi sebelum penjualan.');
    }

    var remaining = quantity;
    var consumed = 0;
    while (remaining > 0) {
      var rows = await txn.query('product_package_containers',
        where: "product_id = ? AND status = 'open' AND quantity_remaining > 0",
        whereArgs: [productId], orderBy: 'id ASC', limit: 1);
      var openedBySale = false;
      if (rows.isEmpty) {
        rows = await txn.query('product_package_containers',
          where: "product_id = ? AND status = 'sealed' AND quantity_remaining > 0",
          whereArgs: [productId], orderBy: 'id ASC', limit: 1);
        if (rows.isEmpty) throw StateError('Kemasan fisik produk tidak mencukupi. Penjualan dibatalkan.');
        openedBySale = true;
        await txn.update('product_package_containers',
          {'status': 'open', 'opened_at': createdAt, 'updated_at': createdAt},
          where: 'id = ?', whereArgs: [rows.first['id']]);
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': rows.first['id'],
          'event_type': 'package_opened_for_sale', 'quantity': packageSize,
          'stock_before': stockBefore - consumed, 'stock_after': stockBefore - consumed,
          'reference_type': 'sale', 'reference_id': saleId, 'created_at': createdAt,
        });
        rows = await txn.query('product_package_containers',
          where: 'id = ?', whereArgs: [rows.first['id']], limit: 1);
      }

      final container = rows.first;
      final available = container['quantity_remaining'] as int? ?? 0;
      final take = available < remaining ? available : remaining;
      if (take <= 0) throw StateError('Isi kemasan tidak valid.');
      final after = available - take;
      await txn.update('product_package_containers', {
        'quantity_remaining': after, 'status': after == 0 ? 'empty' : 'open',
        'updated_at': createdAt,
      }, where: 'id = ?', whereArgs: [container['id']]);
      await txn.insert('product_package_allocations', {
        'sale_id': saleId, 'sale_item_id': saleItemId,
        'container_id': container['id'], 'quantity': take,
        'opened_by_sale': openedBySale ? 1 : 0, 'created_at': createdAt,
      });
      consumed += take;
      remaining -= take;
      await txn.insert('product_package_events', {
        'product_id': productId, 'container_id': container['id'],
        'event_type': 'sale_out', 'quantity': take,
        'stock_before': stockBefore - consumed + take,
        'stock_after': stockBefore - consumed,
        'reference_type': 'sale', 'reference_id': saleId, 'created_at': createdAt,
      });
    }
  }

  static Future<void> restoreSaleAllocations(Transaction txn, {
    required int saleId, required String createdAt,
  }) async {
    final allocations = await txn.query('product_package_allocations',
      where: 'sale_id = ?', whereArgs: [saleId], orderBy: 'id ASC');
    for (final allocation in allocations) {
      if ((allocation['returned_quantity'] as int? ?? 0) != 0) {
        throw StateError('Alokasi kemasan sudah memiliki retur; pembatalan penuh ditolak.');
      }
      final containerId = allocation['container_id'] as int;
      final quantity = allocation['quantity'] as int? ?? 0;
      final containers = await txn.query('product_package_containers',
        where: 'id = ?', whereArgs: [containerId], limit: 1);
      if (containers.isEmpty) throw StateError('Wadah kemasan asal tidak ditemukan. Pembatalan dihentikan.');
      final container = containers.first;
      final packageSize = container['package_size'] as int? ?? 0;
      final restored = (container['quantity_remaining'] as int? ?? 0) + quantity;
      if (restored > packageSize) throw StateError('Pemulihan kemasan melebihi kapasitas wadah.');
      final reseal = (allocation['opened_by_sale'] as int? ?? 0) == 1 && restored == packageSize;
      await txn.update('product_package_containers', {
        'quantity_remaining': restored, 'status': reseal ? 'sealed' : 'open',
        'opened_at': reseal ? null : (container['opened_at'] ?? createdAt),
        'updated_at': createdAt,
      }, where: 'id = ?', whereArgs: [containerId]);
      await txn.insert('product_package_events', {
        'product_id': container['product_id'], 'container_id': containerId,
        'event_type': 'sale_cancel_restore', 'quantity': quantity,
        'stock_before': 0, 'stock_after': 0,
        'reference_type': 'sale_cancel', 'reference_id': saleId, 'created_at': createdAt,
      });
    }
  }

    // Penjualan yang dibuat sebelum pelacakan kemasan aktif tidak memiliki
    // product_package_allocations. Saat dibatalkan, stok dasarnya tetap harus
    // dikembalikan ke ledger sebagai barang lepas agar kedua saldo tetap sama.
    final legacyItems = await txn.rawQuery('''
      SELECT si.id AS sale_item_id, si.product_id, si.quantity,
        p.package_tracking_enabled, p.package_size
      FROM sale_items si
      JOIN products p ON p.id = si.product_id
      WHERE si.sale_id = ? AND si.variant_id IS NULL
        AND p.package_tracking_enabled = 1
        AND NOT EXISTS (
          SELECT 1 FROM product_package_allocations pa
          WHERE pa.sale_item_id = si.id
        )
      ORDER BY si.id ASC
    ''', [saleId]);
    for (final item in legacyItems) {
      final productId = (item['product_id'] as num?)?.toInt();
      final packageSize = (item['package_size'] as num?)?.toInt() ?? 0;
      var remaining = (item['quantity'] as num?)?.toInt() ?? 0;
      if (productId == null || packageSize <= 0 || remaining <= 0) {
        throw StateError('Data penjualan lama tidak valid untuk pemulihan ledger kemasan.');
      }
      while (remaining > 0) {
        final restored = remaining < packageSize ? remaining : packageSize;
        final containerId = await txn.insert('product_package_containers', {
          'product_id': productId,
          'package_size': packageSize,
          'quantity_remaining': restored,
          'status': 'open',
          'opened_at': createdAt,
          'created_at': createdAt,
          'updated_at': createdAt,
        });
        await txn.insert('product_package_events', {
          'product_id': productId,
          'container_id': containerId,
          'event_type': 'legacy_sale_cancel_restore',
          'quantity': restored,
          'reference_type': 'sale_cancel',
          'reference_id': saleId,
          'notes': 'Pemulihan stok dari penjualan sebelum pelacakan kemasan diaktifkan; asal wadah tidak tersedia.',
          'created_at': createdAt,
        });
        remaining -= restored;
      }
    }

  static Future<bool> restoreReturnAllocations(Transaction txn, {
    required int productId, required int saleItemId, required int returnItemId,
    required int saleReturnId, required int quantity, required String createdAt,
  }) async {
    final allocations = await txn.query('product_package_allocations',
      where: 'sale_item_id = ?', whereArgs: [saleItemId], orderBy: 'id ASC');
    if (allocations.isEmpty) {
      final products = await txn.query('products',
        columns: ['package_tracking_enabled', 'package_size'],
        where: 'id = ?', whereArgs: [productId], limit: 1);
      if (products.isEmpty ||
          (products.first['package_tracking_enabled'] as int? ?? 0) != 1) {
        return false;
      }
      final packageSize = products.first['package_size'] as int? ?? 0;
      if (packageSize <= 0) {
        throw StateError('Ukuran kemasan produk tidak valid untuk retur penjualan lama.');
      }
      // Penjualan lama terjadi sebelum pelacakan kemasan aktif sehingga tidak
      // memiliki alokasi wadah asal. Catat barang kembali sebagai stok lepas
      // dalam wadah retur tersendiri; jangan mengarang asal kemasannya.
      var remainingLegacy = quantity;
      while (remainingLegacy > 0) {
        final restored = remainingLegacy < packageSize ? remainingLegacy : packageSize;
        final containerId = await txn.insert('product_package_containers', {
          'product_id': productId,
          'package_size': packageSize,
          'quantity_remaining': restored,
          'status': 'open',
          'opened_at': createdAt,
          'created_at': createdAt,
          'updated_at': createdAt,
        });
        await txn.insert('product_package_events', {
          'product_id': productId,
          'container_id': containerId,
          'event_type': 'legacy_sale_return_restore',
          'quantity': restored,
          'reference_type': 'sale_return',
          'reference_id': saleReturnId,
          'notes': 'Retur dari penjualan sebelum pelacakan kemasan diaktifkan; asal wadah tidak tersedia.',
          'created_at': createdAt,
        });
        remainingLegacy -= restored;
      }
      return true;
    }
    var remaining = quantity;
    for (final allocation in allocations) {
      if (remaining <= 0) break;
      final allocated = allocation['quantity'] as int? ?? 0;
      final alreadyReturned = allocation['returned_quantity'] as int? ?? 0;
      final available = allocated - alreadyReturned;
      if (available <= 0) continue;
      final take = available < remaining ? available : remaining;
      final containerId = allocation['container_id'] as int;
      final containers = await txn.query('product_package_containers',
        where: 'id = ?', whereArgs: [containerId], limit: 1);
      if (containers.isEmpty) throw StateError('Wadah kemasan asal tidak ditemukan untuk retur.');
      final container = containers.first;
      final packageSize = container['package_size'] as int? ?? 0;
      final restored = (container['quantity_remaining'] as int? ?? 0) + take;
      if (restored > packageSize) throw StateError('Retur melebihi kapasitas wadah kemasan asal.');
      final reseal = (allocation['opened_by_sale'] as int? ?? 0) == 1 && restored == packageSize;
      await txn.update('product_package_containers', {
        'quantity_remaining': restored, 'status': reseal ? 'sealed' : 'open',
        'opened_at': reseal ? null : (container['opened_at'] ?? createdAt),
        'updated_at': createdAt,
      }, where: 'id = ?', whereArgs: [containerId]);
      await txn.update('product_package_allocations',
        {'returned_quantity': alreadyReturned + take},
        where: 'id = ?', whereArgs: [allocation['id']]);
      await txn.insert('sale_return_package_allocations', {
        'sale_return_item_id': returnItemId,
        'package_allocation_id': allocation['id'],
        'quantity': take, 'created_at': createdAt,
      });
      await txn.insert('product_package_events', {
        'product_id': container['product_id'], 'container_id': containerId,
        'event_type': 'sale_return_restore', 'quantity': take,
        'stock_before': 0, 'stock_after': 0,
        'reference_type': 'sale_return', 'reference_id': saleReturnId,
        'created_at': createdAt,
      });
      remaining -= take;
    }
    if (remaining > 0) throw StateError('Alokasi kemasan asal tidak cukup untuk retur.');
    return true;
  }
}
