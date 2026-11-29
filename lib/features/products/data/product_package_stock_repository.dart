import 'package:sqflite/sqflite.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/database/app_database.dart';

/// Manages the physical package ledger for products that explicitly opt in.
///
/// The ordinary products.stock value remains the canonical base-unit balance.
/// This repository currently provides safe activation and read-only summaries;
/// transaction integrations are added separately so legacy flows stay unchanged.
class ProductPackageStockRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  /// Activates package tracking only after the physical count reconciles exactly
  /// with the existing base-unit stock. No stock or cost batch is rewritten.
  Future<void> activate({
    required int productId,
    required String packageUnitName,
    required int packageSize,
    required String baseUnitName,
    required int sealedPackageCount,
    required int openedPackageQuantity,
    required bool confirmPhysicalCount,
  }) async {
    AuthSession.instance.requireAdmin(
      'Pengaturan stok kemasan hanya dapat diakses Admin.',
    );

    final packageName = packageUnitName.trim();
    final baseName = baseUnitName.trim();
    if (packageName.isEmpty || baseName.isEmpty) {
      throw ArgumentError('Nama satuan kemasan dan satuan dasar wajib diisi.');
    }
    if (packageSize <= 0 ||
        sealedPackageCount < 0 ||
        openedPackageQuantity < 0 ||
        openedPackageQuantity >= packageSize) {
      throw ArgumentError('Ukuran dan jumlah kemasan tidak valid.');
    }
    if (!confirmPhysicalCount) {
      throw StateError('Konfirmasi jumlah fisik wajib diberikan.');
    }

    final db = await _db;
    await db.transaction((txn) async {
      final products = await txn.query(
        'products',
        columns: ['id', 'name', 'stock', 'track_stock', 'package_tracking_enabled'],
        where: 'id = ? AND is_active = 1',
        whereArgs: [productId],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('Produk tidak ditemukan atau sudah dinonaktifkan.');
      }
      final product = products.first;
      if ((product['track_stock'] as int? ?? 0) != 1) {
        throw StateError('Aktifkan pemantauan stok produk terlebih dahulu.');
      }
      if ((product['package_tracking_enabled'] as int? ?? 0) == 1) {
        throw StateError('Pelacakan kemasan produk ini sudah aktif.');
      }

      final stock = (product['stock'] as num?)?.toInt() ?? 0;
      final physicalCount =
          sealedPackageCount * packageSize + openedPackageQuantity;
      if (physicalCount != stock) {
        throw StateError(
          'Jumlah fisik $physicalCount $baseName tidak sama dengan stok sistem '
          '$stock $baseName. Lakukan stok opname terlebih dahulu.',
        );
      }

      final now = DateTime.now().toIso8601String();
      for (var index = 0; index < sealedPackageCount; index++) {
        await txn.insert('product_package_containers', {
          'product_id': productId,
          'package_size': packageSize,
          'quantity_remaining': packageSize,
          'status': 'sealed',
          'created_at': now,
        });
      }

      if (openedPackageQuantity > 0) {
        final containerId = await txn.insert('product_package_containers', {
          'product_id': productId,
          'package_size': packageSize,
          'quantity_remaining': openedPackageQuantity,
          'status': 'open',
          'opened_at': now,
          'created_at': now,
        });
        await txn.insert('product_package_events', {
          'product_id': productId,
          'container_id': containerId,
          'event_type': 'opening_balance_open',
          'quantity': openedPackageQuantity,
          'stock_before': stock,
          'stock_after': stock,
          'notes': 'Saldo awal kemasan terbuka saat aktivasi.',
          'created_at': now,
        });
      }

      await txn.update(
        'products',
        {
          'package_tracking_enabled': 1,
          'package_unit_name': packageName,
          'package_size': packageSize,
          'base_unit_name': baseName,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [productId],
      );
      await txn.insert('product_package_events', {
        'product_id': productId,
        'event_type': 'tracking_activated',
        'quantity': physicalCount,
        'stock_before': stock,
        'stock_after': stock,
        'notes':
            'Aktivasi $sealedPackageCount kemasan utuh dan $openedPackageQuantity $baseName terbuka; $packageUnitName berisi $packageSize $baseName.',
        'created_at': now,
      });
    });
  }

  /// Returns package counts and checks their sum against the canonical stock.
  Future<Map<String, Object?>> getSummary(int productId) async {
    AuthSession.instance.requireCashierOrAdmin(
      'Akses stok kemasan tidak tersedia untuk akun Mekanik.',
    );
    final db = await _db;
    final products = await db.query(
      'products',
      columns: [
        'id',
        'name',
        'stock',
        'package_tracking_enabled',
        'package_unit_name',
        'package_size',
        'base_unit_name',
      ],
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    );
    if (products.isEmpty) throw StateError('Produk tidak ditemukan.');
    final product = products.first;
    final enabled = (product['package_tracking_enabled'] as int? ?? 0) == 1;
    final containers = enabled
        ? await db.rawQuery(
            '''
            SELECT
              COALESCE(SUM(CASE WHEN status = 'sealed' THEN 1 ELSE 0 END), 0) AS sealed_count,
              COALESCE(SUM(CASE WHEN status = 'open' THEN quantity_remaining ELSE 0 END), 0) AS opened_quantity,
              COALESCE(SUM(quantity_remaining), 0) AS physical_quantity
            FROM product_package_containers
            WHERE product_id = ?
            ''',
            [productId],
          )
        : const <Map<String, Object?>>[];
    final sealedCount = containers.isEmpty
        ? 0
        : (containers.first['sealed_count'] as num).toInt();
    final openedQuantity = containers.isEmpty
        ? 0
        : (containers.first['opened_quantity'] as num).toInt();
    final physicalQuantity = containers.isEmpty
        ? 0
        : (containers.first['physical_quantity'] as num).toInt();
    final systemStock = (product['stock'] as num?)?.toInt() ?? 0;
    return {
      ...product,
      'sealed_package_count': sealedCount,
      'opened_package_quantity': openedQuantity,
      'physical_quantity': physicalQuantity,
      'is_reconciled': !enabled || physicalQuantity == systemStock,
    };
  }
}
