import 'package:sqflite/sqflite.dart';

/// Tracks physical package containers consumed by service spareparts.
/// The caller owns the surrounding transaction and updates products.stock/HPP.
class ServicePartPackageAllocationRepository {
  static Future<void> consumeForService(
    Transaction txn, {
    required int productId,
    required int serviceOrderId,
    required int serviceOrderItemId,
    required int quantity,
    required int stockBefore,
    required String createdAt,
  }) async {
    final products = await txn.query(
      'products',
      columns: ['package_tracking_enabled', 'package_size'],
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    );
    if (products.isEmpty ||
        (products.first['package_tracking_enabled'] as num?)?.toInt() != 1) {
      return;
    }

    final packageSize = (products.first['package_size'] as num?)?.toInt() ?? 0;
    if (packageSize <= 0) {
      throw StateError('Ukuran kemasan sparepart servis tidak valid.');
    }
    final totals = await txn.rawQuery(
      'SELECT COALESCE(SUM(quantity_remaining), 0) AS total '
      'FROM product_package_containers WHERE product_id = ?',
      [productId],
    );
    final physical = (totals.first['total'] as num?)?.toInt() ?? 0;
    if (physical != stockBefore) {
      throw StateError(
        'Stok kemasan sparepart tidak sinkron dengan stok sistem '
        '($physical/$stockBefore). Rekonsiliasi terlebih dahulu.',
      );
    }

    var remaining = quantity;
    var consumed = 0;
    while (remaining > 0) {
      var rows = await txn.query(
        'product_package_containers',
        where: "product_id = ? AND status = 'open' AND quantity_remaining > 0",
        whereArgs: [productId],
        orderBy: 'id ASC',
        limit: 1,
      );
      if (rows.isEmpty) {
        rows = await txn.query(
          'product_package_containers',
          where: "product_id = ? AND status = 'sealed' AND quantity_remaining > 0",
          whereArgs: [productId],
          orderBy: 'id ASC',
          limit: 1,
        );
      }
      if (rows.isEmpty) {
        throw StateError('Kemasan fisik sparepart tidak mencukupi untuk servis.');
      }

      final container = rows.first;
      final containerId = (container['id'] as num).toInt();
      final previousQuantity =
          (container['quantity_remaining'] as num?)?.toInt() ?? 0;
      final previousStatus = container['status']?.toString() ?? 'empty';
      final previousOpenedAt = container['opened_at']?.toString();
      if (previousQuantity <= 0) {
        throw StateError('Isi wadah sparepart tidak valid.');
      }
      final take = previousQuantity < remaining ? previousQuantity : remaining;
      final nextQuantity = previousQuantity - take;
      final nextStatus = nextQuantity == 0 ? 'empty' : 'open';

      await txn.update(
        'product_package_containers',
        {
          'quantity_remaining': nextQuantity,
          'status': nextStatus,
          'opened_at': previousStatus == 'sealed'
              ? createdAt
              : previousOpenedAt,
          'updated_at': createdAt,
        },
        where: 'id = ?',
        whereArgs: [containerId],
      );
      final allocationId = await txn.insert('service_part_package_allocations', {
        'service_order_item_id': serviceOrderItemId,
        'container_id': containerId,
        'quantity': take,
        'previous_quantity_remaining': previousQuantity,
        'previous_status': previousStatus,
        'previous_opened_at': previousOpenedAt,
        'expected_quantity_remaining': nextQuantity,
        'expected_status': nextStatus,
        'created_at': createdAt,
      });
      await txn.insert('product_package_events', {
        'product_id': productId,
        'container_id': containerId,
        'event_type': 'service_part_out',
        'quantity': take,
        'stock_before': stockBefore - consumed,
        'stock_after': stockBefore - consumed - take,
        'reference_type': 'service_part_package_allocation',
        'reference_id': allocationId,
        'notes': 'Sparepart digunakan pada nota servis #$serviceOrderId.',
        'created_at': createdAt,
      });

      consumed += take;
      remaining -= take;
    }
  }

  /// Restores exact source containers. It refuses to reverse if any container
  /// has changed since the service allocation was recorded.
  static Future<bool> restoreForServiceItem(
    Transaction txn, {
    required int serviceOrderItemId,
    required int expectedQuantity,
    required String createdAt,
    required int serviceOrderId,
    bool allowLaterSameOrderEvents = false,
  }) async {
    final allocations = await txn.query(
      'service_part_package_allocations',
      where: 'service_order_item_id = ?',
      whereArgs: [serviceOrderItemId],
      orderBy: 'id ASC',
    );
    if (allocations.isEmpty) return false;

    final allocatedQuantity = allocations.fold<int>(
      0,
      (sum, row) => sum + ((row['quantity'] as num?)?.toInt() ?? 0),
    );
    if (allocatedQuantity != expectedQuantity) {
      throw StateError(
        'Alokasi wadah sparepart servis tidak lengkap. Pemulihan stok dihentikan.',
      );
    }

    for (final allocation in allocations) {
      final allocationId = (allocation['id'] as num).toInt();
      final containerId = (allocation['container_id'] as num).toInt();
      final expectedQuantityRemaining =
          (allocation['expected_quantity_remaining'] as num).toInt();
      final expectedStatus = allocation['expected_status']?.toString();
      final containers = await txn.query(
        'product_package_containers',
        where: 'id = ?',
        whereArgs: [containerId],
        limit: 1,
      );
      if (containers.isEmpty ||
          (containers.first['quantity_remaining'] as num?)?.toInt() !=
              expectedQuantityRemaining ||
          containers.first['status']?.toString() != expectedStatus) {
        throw StateError(
          'Wadah sparepart sudah berubah setelah dipakai servis. '
          'Pembatalan ditolak agar stok tidak bertambah dua kali.',
        );
      }

      final allocationEvents = await txn.query(
        'product_package_events',
        columns: ['id'],
        where: "reference_type = 'service_part_package_allocation' AND reference_id = ?",
        whereArgs: [allocationId],
        orderBy: 'id DESC',
        limit: 1,
      );
      if (allocationEvents.isEmpty) {
        throw StateError('Riwayat pemakaian wadah servis tidak ditemukan.');
      }
      final laterEvents = allowLaterSameOrderEvents
          ? await txn.rawQuery('''
              SELECT id FROM product_package_events
              WHERE container_id = ? AND id > ?
                AND NOT (
                  (reference_type = 'service_part_package_allocation'
                    AND reference_id IN (
                      SELECT a.id
                      FROM service_part_package_allocations a
                      JOIN service_order_items i ON i.id = a.service_order_item_id
                      WHERE i.service_order_id = ?
                    ))
                  OR
                  (reference_type = 'service_part_restore'
                    AND reference_id IN (
                      SELECT i.id FROM service_order_items i
                      WHERE i.service_order_id = ?
                    ))
                )
              LIMIT 1
            ''', [containerId, allocationEvents.first['id'], serviceOrderId, serviceOrderId])
          : await txn.query(
              'product_package_events',
              columns: ['id'],
              where: 'container_id = ? AND id > ?',
              whereArgs: [containerId, allocationEvents.first['id']],
              limit: 1,
            );
      if (laterEvents.isNotEmpty) {
        throw StateError(
          'Wadah sparepart memiliki aktivitas setelah dipakai servis. '
          'Batalkan aktivitas berikutnya terlebih dahulu.',
        );
      }
    }

    for (final allocation in allocations) {
      final containerId = (allocation['container_id'] as num).toInt();
      final previousQuantity =
          (allocation['previous_quantity_remaining'] as num).toInt();
      final previousStatus = allocation['previous_status']?.toString();
      final previousOpenedAt = allocation['previous_opened_at']?.toString();
      final container = (await txn.query(
        'product_package_containers',
        where: 'id = ?',
        whereArgs: [containerId],
        limit: 1,
      )).first;
      final productId = (container['product_id'] as num).toInt();
      final before = (container['quantity_remaining'] as num).toInt();
      await txn.update(
        'product_package_containers',
        {
          'quantity_remaining': previousQuantity,
          'status': previousStatus,
          'opened_at': previousOpenedAt,
          'updated_at': createdAt,
        },
        where: 'id = ?',
        whereArgs: [containerId],
      );
      await txn.insert('product_package_events', {
        'product_id': productId,
        'container_id': containerId,
        'event_type': 'service_part_restore',
        'quantity': (allocation['quantity'] as num).toInt(),
        'stock_before': before,
        'stock_after': previousQuantity,
        'reference_type': 'service_part_restore',
        'reference_id': serviceOrderItemId,
        'notes': 'Pemulihan sparepart dari nota servis #$serviceOrderId.',
        'created_at': createdAt,
      });
    }
    return true;
  }
}
