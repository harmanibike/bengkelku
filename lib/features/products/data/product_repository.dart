import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/auth/activity_log_repository.dart';
import '../../../core/auth/auth_session.dart';

class ProductRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<List<Map<String, Object?>>> getCategories() async {
    AuthSession.instance.requireCashierOrAdmin('Akses kategori tidak tersedia untuk akun Mekanik.');
    final db = await _db;
    return db.query('product_categories', orderBy: 'name COLLATE NOCASE ASC');
  }

  Future<int> addCategory(String name) async {
    AuthSession.instance.requireAdmin('Pengelolaan kategori hanya dapat diakses Admin.');
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Nama kategori wajib diisi.');
    final db = await _db;
    return db.transaction((txn) async {
      final id = await txn.insert('product_categories', {'name': value});
      await ActivityLogRepository.record(txn,
        action: 'product_category_created',
        description: 'Menambahkan kategori produk $value.',
        entityType: 'product_category', entityId: id);
      return id;
    });
  }

  Future<int> updateCategory({required int id, required String name}) async {
    AuthSession.instance.requireAdmin('Pengelolaan kategori hanya dapat diakses Admin.');
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Nama kategori wajib diisi.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('product_categories', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Kategori tidak ditemukan.');
      final oldName = rows.first['name'].toString();
      final updated = await txn.update('product_categories', {
        'name': value, 'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id = ?', whereArgs: [id]);
      await txn.update('products', {'category': value}, where: 'category = ?', whereArgs: [oldName]);
      await ActivityLogRepository.record(txn,
        action: 'product_category_updated',
        description: 'Mengubah kategori produk $oldName menjadi $value.',
        entityType: 'product_category', entityId: id);
      return updated;
    });
  }

  Future<int> deleteCategory(int id) async {
    AuthSession.instance.requireAdmin('Pengelolaan kategori hanya dapat diakses Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('product_categories', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) return 0;
      final name = rows.first['name'].toString();
      await txn.update('products', {'category': null}, where: 'category = ?', whereArgs: [name]);
      final deleted = await txn.delete('product_categories', where: 'id = ?', whereArgs: [id]);
      await ActivityLogRepository.record(txn,
        action: 'product_category_deleted',
        description: 'Menghapus kategori produk $name. Produk terkait tetap disimpan tanpa kategori.',
        entityType: 'product_category', entityId: id);
      return deleted;
    });
  }

  Future<List<Map<String, Object?>>> getProducts({
    String keyword = '',
    bool includeInactive = false,
    int? limit,
    int offset = 0,
  }) async {
    final db = await _db;
    final query = keyword.trim();
    AuthSession.instance.requireCashierOrAdmin('Akses produk tidak tersedia untuk akun Mekanik.');
    final where = <String>[];
    final args = <Object?>[];
    if (!includeInactive) {
      where.add('is_active = 1');
    }
    if (query.isNotEmpty) {
      where.add('(name LIKE ? OR sku LIKE ? OR barcode LIKE ? OR category LIKE ? OR brand LIKE ?)');
      final term = '%$query%';
      args.addAll([term, term, term, term, term]);
    }
    return db.query(
      'products',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'name COLLATE NOCASE ASC',
      limit: limit,
      offset: limit == null ? null : offset,
    );
  }

  Future<int> addProduct({
    String? sku,
    String? barcode,
    required String name,
    String? category,
    String? brand,
    String unit = 'pcs',
    int purchasePrice = 0,
    int sellingPrice = 0,
    int wholesalePrice = 0,
    int initialStock = 0,
    int minimumStock = 0,
    bool trackStock = true,
    String? description,
    String? imagePath,
  }) async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final id = await txn.insert('products', {
        'sku': _nullable(sku),
        'barcode': _nullable(barcode),
        'name': name.trim(),
        'category': _nullable(category),
        'brand': _nullable(brand),
        'unit': unit.trim().isEmpty ? 'pcs' : unit.trim(),
        'purchase_price': purchasePrice,
        'selling_price': sellingPrice,
        'wholesale_price': wholesalePrice,
        'stock': trackStock ? initialStock : 0,
        'minimum_stock': minimumStock,
        'track_stock': trackStock ? 1 : 0,
        'description': _nullable(description),
        'image_path': _nullable(imagePath),
        'is_active': 1,
      });
      if (trackStock && initialStock > 0) {
        await txn.insert('inventory_cost_batches', {
          'product_id': id,
          'batch_code': 'OPENING-$id',
          'quantity_received': initialStock,
          'quantity_remaining': initialStock,
          'unit_cost': purchasePrice,
          'received_at': DateTime.now().toIso8601String(),
          'notes': 'Stok awal produk',
        });
        await txn.insert('stock_movements', {
          'product_id': id,
          'movement_type': 'in',
          'quantity': initialStock,
          'stock_before': 0,
          'stock_after': initialStock,
          'reference_type': 'initial_stock',
          'reference_id': id,
          'notes': 'Stok awal produk',
        });
      }
      await ActivityLogRepository.record(
        txn,
        action: 'product_created',
        description: 'Menambahkan produk $name dengan stok awal ${trackStock ? initialStock : 0}.',
        entityType: 'product',
        entityId: id,
      );
      return id;
    });
  }

  Future<int> updateProduct({
    required int id,
    String? sku,
    String? barcode,
    required String name,
    String? category,
    String? brand,
    String unit = 'pcs',
    int purchasePrice = 0,
    int sellingPrice = 0,
    int wholesalePrice = 0,
    int minimumStock = 0,
    bool trackStock = true,
    String? description,
    String? imagePath,
  }) async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final existing = await txn.query(
        'products',
        columns: ['stock', 'track_stock', 'name', 'package_tracking_enabled'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (existing.isEmpty) throw StateError('Produk tidak ditemukan.');
      final currentStock = existing.first['stock'] as int? ?? 0;
      if (!trackStock &&
          (existing.first['package_tracking_enabled'] as num?)?.toInt() == 1) {
        throw StateError('Pelacakan stok tidak dapat dinonaktifkan selama pelacakan kemasan produk masih aktif.');
      }
      if (!trackStock && currentStock > 0) {
        throw StateError(
          'Stok produk masih $currentStock. Kosongkan stok melalui penyesuaian stok sebelum menonaktifkan pemantauan stok.',
        );
      }
      if (name.trim().isEmpty) throw ArgumentError('Nama produk wajib diisi.');
      if ([purchasePrice, sellingPrice, wholesalePrice, minimumStock].any((value) => value < 0)) {
        throw ArgumentError('Harga dan batas stok tidak boleh negatif.');
      }
      final updated = await txn.update('products', {
        'sku': _nullable(sku),
        'barcode': _nullable(barcode),
        'name': name.trim(),
        'category': _nullable(category),
        'brand': _nullable(brand),
        'unit': unit.trim().isEmpty ? 'pcs' : unit.trim(),
        'purchase_price': purchasePrice,
        'selling_price': sellingPrice,
        'wholesale_price': wholesalePrice,
        'minimum_stock': minimumStock,
        'track_stock': trackStock ? 1 : 0,
        'description': _nullable(description),
        'image_path': _nullable(imagePath),
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id = ?', whereArgs: [id]);
      if (updated > 0) {
        await ActivityLogRepository.record(
          txn,
          action: 'product_updated',
          description: 'Memperbarui data produk $name.',
          entityType: 'product',
          entityId: id,
        );
      }
      return updated;
    });
  }

  Future<void> adjustStock({
    required int productId,
    required int quantity,
    required bool isStockIn,
    String? notes,
    int? sealedPackageCount,
    int? looseQuantity,
  }) async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    if (quantity <= 0) {
      throw ArgumentError('Jumlah stok harus lebih dari nol.');
    }
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'products',
        columns: ['stock', 'track_stock', 'name', 'purchase_price', 'package_tracking_enabled'],
        where: 'id = ? AND is_active = 1',
        whereArgs: [productId],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('Produk tidak ditemukan atau sudah dinonaktifkan.');
      }
      if ((rows.first['track_stock'] as int? ?? 1) != 1) {
        throw StateError('Pelacakan stok produk ini sedang dinonaktifkan.');
      }
      final packageTracked = (rows.first['package_tracking_enabled'] as num?)?.toInt() == 1;
      final before = rows.first['stock'] as int? ?? 0;
      final packageRows = packageTracked
          ? await txn.query('products', columns: ['package_size', 'package_unit_name', 'base_unit_name'],
              where: 'id = ?', whereArgs: [productId], limit: 1)
          : const <Map<String, Object?>>[];
      final packageSize = packageTracked ? (packageRows.first['package_size'] as num?)?.toInt() ?? 0 : 0;
      if (packageTracked && packageSize <= 0) {
        throw StateError('Ukuran kemasan tidak valid. Perbaiki konfigurasi kemasan sebelum penyesuaian.');
      }
      final adjustedQuantity = packageTracked && isStockIn
          ? ((sealedPackageCount ?? -1) * packageSize + (looseQuantity ?? -1))
          : quantity;
      if (packageTracked && isStockIn) {
        if ((sealedPackageCount ?? -1) < 0 ||
            (looseQuantity ?? -1) < 0 ||
                        adjustedQuantity <= 0 ||
            adjustedQuantity != quantity) {
          throw ArgumentError('Jumlah masuk harus sama dengan (kemasan utuh × isi per kemasan) + barang lepas; barang lepas harus kurang dari satu kemasan.');
        }
      }
      final after = isStockIn ? before + quantity : before - quantity;
      if (after < 0) {
        throw StateError('Stok tidak mencukupi. Stok saat ini: $before.');
      }
      final now = DateTime.now().toIso8601String();
      if (isStockIn) {
        final unitCost = rows.first['purchase_price'] as int? ?? 0;
        if (packageTracked) {
          final nowForContainers = DateTime.now().toIso8601String();
          for (var index = 0; index < (sealedPackageCount ?? 0); index++) {
            final containerId = await txn.insert('product_package_containers', {
              'product_id': productId, 'package_size': packageSize,
              'quantity_remaining': packageSize, 'status': 'sealed',
              'created_at': nowForContainers, 'updated_at': nowForContainers,
            });
            await txn.insert('product_package_events', {
              'product_id': productId, 'container_id': containerId,
              'event_type': 'manual_adjustment_in_sealed', 'quantity': packageSize,
              'stock_before': before, 'stock_after': after,
              'reference_type': 'manual_adjustment', 'reference_id': productId,
              'notes': _nullable(notes), 'created_at': nowForContainers,
            });
          }
          var looseRemaining = looseQuantity ?? 0;
          while (looseRemaining > 0) {
            final quantityInContainer = looseRemaining < packageSize ? looseRemaining : packageSize;
            final containerId = await txn.insert('product_package_containers', {
              'product_id': productId, 'package_size': packageSize,
              'quantity_remaining': quantityInContainer, 'status': 'open',
              'opened_at': nowForContainers, 'created_at': nowForContainers,
              'updated_at': nowForContainers,
            });
            await txn.insert('product_package_events', {
              'product_id': productId, 'container_id': containerId,
              'event_type': 'manual_adjustment_in_loose', 'quantity': quantityInContainer,
              'stock_before': before, 'stock_after': after,
              'reference_type': 'manual_adjustment', 'reference_id': productId,
              'notes': _nullable(notes), 'created_at': nowForContainers,
            });
            looseRemaining -= quantityInContainer;
          }
        }
        await txn.insert('inventory_cost_batches', {
          'product_id': productId,
          'batch_code': 'ADJ-$productId-${DateTime.now().microsecondsSinceEpoch}',
          'quantity_received': quantity,
          'quantity_remaining': quantity,
          'unit_cost': unitCost,
          'received_at': now,
          'notes': 'Penambahan stok manual',
        });
      } else {
        if (packageTracked) {
          final ledger = await txn.rawQuery(
            'SELECT COALESCE(SUM(quantity_remaining),0) AS total FROM product_package_containers WHERE product_id=?',
            [productId],
          );
          final physical = (ledger.first['total'] as num?)?.toInt() ?? 0;
          if (physical != before) {
            throw StateError('Stok kemasan tidak sinkron ($physical/$before). Rekonsiliasi dahulu sebelum stok keluar.');
          }
          var remainingPhysical = quantity;
          final containers = await txn.query('product_package_containers',
            where: "product_id=? AND status IN ('open','sealed') AND quantity_remaining>0",
            whereArgs: [productId],
            orderBy: "CASE status WHEN 'open' THEN 0 ELSE 1 END, id ASC");
          for (final container in containers) {
            if (remainingPhysical <= 0) break;
            final available = (container['quantity_remaining'] as num?)?.toInt() ?? 0;
            final take = available < remainingPhysical ? available : remainingPhysical;
            if (take <= 0) continue;
            final isSealed = container['status'] == 'sealed';
            final remainingInContainer = available - take;
            final nowForContainer = DateTime.now().toIso8601String();
            await txn.update('product_package_containers', {
              'status': remainingInContainer == 0 ? 'empty' : 'open',
              'quantity_remaining': remainingInContainer,
              if (isSealed) 'opened_at': nowForContainer,
              'updated_at': nowForContainer,
            }, where: 'id=?', whereArgs: [container['id']]);
            if (isSealed) {
              await txn.insert('product_package_events', {
                'product_id': productId, 'container_id': container['id'],
                'event_type': 'manual_adjustment_package_opened',
                'quantity': available, 'stock_before': before,
                'stock_after': before, 'reference_type': 'manual_adjustment',
                'reference_id': productId, 'notes': 'Kemasan dibuka saat stok keluar manual.',
                'created_at': nowForContainer,
              });
            }
            await txn.insert('product_package_events', {
              'product_id': productId, 'container_id': container['id'],
              'event_type': 'manual_adjustment_out', 'quantity': take,
              'stock_before': before - (quantity - remainingPhysical),
              'stock_after': before - (quantity - remainingPhysical) - take,
              'reference_type': 'manual_adjustment', 'reference_id': productId,
              'notes': _nullable(notes), 'created_at': nowForContainer,
            });
            remainingPhysical -= take;
          }
          if (remainingPhysical > 0) {
            throw StateError('Jumlah fisik kemasan tidak mencukupi untuk stok keluar.');
          }
        }
        var remaining = quantity;
        final batches = await txn.query(
          'inventory_cost_batches',
          where: 'product_id = ? AND variant_id IS NULL AND quantity_remaining > 0',
          whereArgs: [productId],
          orderBy: 'received_at ASC, id ASC',
        );
        for (final batch in batches) {
          if (remaining <= 0) break;
          final available = batch['quantity_remaining'] as int? ?? 0;
          final take = available < remaining ? available : remaining;
          if (take <= 0) continue;
          await txn.update('inventory_cost_batches', {
            'quantity_remaining': available - take,
          }, where: 'id = ?', whereArgs: [batch['id']]);
          remaining -= take;
        }
        if (remaining > 0) {
          throw StateError('Saldo batch biaya tidak cukup untuk mengurangi stok. Kekurangan: $remaining.');
        }
      }
      if (packageTracked) {
        final ledger = await txn.rawQuery(
          'SELECT COALESCE(SUM(quantity_remaining),0) AS total FROM product_package_containers WHERE product_id=?',
          [productId],
        );
        final physical = (ledger.first['total'] as num?)?.toInt() ?? 0;
        if (physical != after) {
          throw StateError('Penyesuaian dibatalkan karena saldo wadah $physical tidak sama dengan stok akhir $after.');
        }
      }
      await txn.update('products', {
        'stock': after,
        'updated_at': now,
      }, where: 'id = ?', whereArgs: [productId]);
      await txn.insert('stock_movements', {
        'product_id': productId,
        'movement_type': isStockIn ? 'in' : 'out',
        'quantity': quantity,
        'stock_before': before,
        'stock_after': after,
        'reference_type': 'manual_adjustment',
        'reference_id': productId,
        'notes': _nullable(notes),
      });
      await ActivityLogRepository.record(
        txn,
        action: 'stock_adjusted',
        description: '${isStockIn ? 'Menambah' : 'Mengurangi'} stok ${rows.first['name']} sebanyak $quantity (stok $before menjadi $after). Alasan: ${_nullable(notes) ?? '-'}',
        entityType: 'product',
        entityId: productId,
      );
    });
  }

  Future<List<Map<String, Object?>>> getProductVariants(int productId) async {
    AuthSession.instance.requireCashierOrAdmin('Akses varian tidak tersedia untuk akun Mekanik.');
    final db = await _db;
    return db.query(
      'product_variants',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: 'is_active DESC, name COLLATE NOCASE ASC, id ASC',
    );
  }

  Future<int> addProductVariant({
    required int productId,
    required String name,
    String? sku,
    String? barcode,
    int purchasePrice = 0,
    int sellingPrice = 0,
    int wholesalePrice = 0,
    int minimumStock = 0,
    bool trackStock = true,
  }) async {
    AuthSession.instance.requireAdmin('Pengelolaan varian hanya dapat diakses Admin.');
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Nama varian wajib diisi.');
    if (purchasePrice < 0 || sellingPrice < 0 || wholesalePrice < 0 || minimumStock < 0) {
      throw ArgumentError('Harga dan batas stok tidak boleh negatif.');
    }
    final db = await _db;
    return db.transaction((txn) async {
      final parent = await txn.query('products',
        columns: ['name', 'package_tracking_enabled'],
        where: 'id = ? AND is_active = 1', whereArgs: [productId], limit: 1);
      if (parent.isEmpty) throw StateError('Produk induk tidak ditemukan atau nonaktif.');
      if ((parent.first['package_tracking_enabled'] as num?)?.toInt() == 1) {
        throw StateError('Varian stok tidak dapat ditambahkan selama pelacakan kemasan aktif. Nonaktifkan pelacakan kemasan melalui prosedur rekonsiliasi terlebih dahulu.');
      }
      await _ensureVariantIdentifiersAvailable(txn, sku: _nullable(sku), barcode: _nullable(barcode));
      final id = await txn.insert('product_variants', {
        'product_id': productId,
        'name': value,
        'sku': _nullable(sku),
        'barcode': _nullable(barcode),
        'purchase_price': purchasePrice,
        'selling_price': sellingPrice,
        'wholesale_price': wholesalePrice,
        'stock': 0,
        'minimum_stock': minimumStock,
        'track_stock': trackStock ? 1 : 0,
        'is_active': 1,
        'created_at': DateTime.now().toIso8601String(),
      });
      await ActivityLogRepository.record(txn,
        action: 'product_variant_created',
        description: 'Menambahkan varian $value pada produk ${parent.first['name']}. Stok awal 0.',
        entityType: 'product_variant', entityId: id);
      return id;
    });
  }

  Future<int> updateProductVariant({
    required int id,
    required String name,
    String? sku,
    String? barcode,
    int purchasePrice = 0,
    int sellingPrice = 0,
    int wholesalePrice = 0,
    int minimumStock = 0,
    bool trackStock = true,
  }) async {
    AuthSession.instance.requireAdmin('Pengelolaan varian hanya dapat diakses Admin.');
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Nama varian wajib diisi.');
    if (purchasePrice < 0 || sellingPrice < 0 || wholesalePrice < 0 || minimumStock < 0) {
      throw ArgumentError('Harga dan batas stok tidak boleh negatif.');
    }
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('product_variants', where: 'id = ? AND is_active = 1', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Varian tidak ditemukan atau sudah nonaktif.');
      final currentStock = rows.first['stock'] as int? ?? 0;
      if (!trackStock && currentStock > 0) {
        throw StateError(
          'Stok varian masih $currentStock. Kosongkan stok melalui penyesuaian stok sebelum menonaktifkan pemantauan stok.',
        );
      }
      await _ensureVariantIdentifiersAvailable(
        txn,
        sku: _nullable(sku),
        barcode: _nullable(barcode),
        exceptVariantId: id,
      );
      final updated = await txn.update('product_variants', {
        'name': value,
        'sku': _nullable(sku),
        'barcode': _nullable(barcode),
        'purchase_price': purchasePrice,
        'selling_price': sellingPrice,
        'wholesale_price': wholesalePrice,
        'minimum_stock': minimumStock,
        'track_stock': trackStock ? 1 : 0,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id = ?', whereArgs: [id]);
      await ActivityLogRepository.record(txn,
        action: 'product_variant_updated',
        description: 'Memperbarui varian $value.',
        entityType: 'product_variant', entityId: id);
      return updated;
    });
  }

  Future<int> deactivateProductVariant(int id) async {
    AuthSession.instance.requireAdmin('Pengelolaan varian hanya dapat diakses Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('product_variants', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) return 0;
      final updated = await txn.update('product_variants', {
        'is_active': 0,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id = ?', whereArgs: [id]);
      await ActivityLogRepository.record(txn,
        action: 'product_variant_deactivated',
        description: 'Menonaktifkan varian ${rows.first['name']}.',
        entityType: 'product_variant', entityId: id);
      return updated;
    });
  }

  /// Salin data master produk dan seluruh variannya tanpa menyalin stok,
  /// SKU, barcode, batch biaya, histori, atau transaksi produk asal.
  Future<int> copyProduct(int productId) async {
    AuthSession.instance.requireAdmin('Penyalinan produk hanya dapat diakses Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('products', where: 'id = ?', whereArgs: [productId], limit: 1);
      if (rows.isEmpty) throw StateError('Produk yang akan disalin tidak ditemukan.');
      final source = rows.first;
      final copiedName = '${source['name']} (Salinan)';
      final now = DateTime.now().toIso8601String();
      final newProductId = await txn.insert('products', {
        'sku': null,
        'barcode': null,
        'name': copiedName,
        'category': source['category'],
        'brand': source['brand'],
        'unit': source['unit'] ?? 'pcs',
        'purchase_price': source['purchase_price'] ?? 0,
        'selling_price': source['selling_price'] ?? 0,
        'wholesale_price': source['wholesale_price'] ?? 0,
        'stock': 0,
        'minimum_stock': source['minimum_stock'] ?? 0,
        'track_stock': source['track_stock'] ?? 1,
        'description': source['description'],
        'image_path': source['image_path'],
        'is_active': 1,
        'created_at': now,
      });
      final variants = await txn.query('product_variants', where: 'product_id = ?', whereArgs: [productId], orderBy: 'id ASC');
      for (final variant in variants) {
        await txn.insert('product_variants', {
          'product_id': newProductId,
          'name': variant['name'],
          'sku': null,
          'barcode': null,
          'purchase_price': variant['purchase_price'] ?? 0,
          'selling_price': variant['selling_price'] ?? 0,
          'wholesale_price': variant['wholesale_price'] ?? 0,
          'stock': 0,
          'minimum_stock': variant['minimum_stock'] ?? 0,
          'track_stock': variant['track_stock'] ?? 1,
          'is_active': variant['is_active'] ?? 1,
          'created_at': now,
        });
      }
      await ActivityLogRepository.record(
        txn,
        action: 'product_copied',
        description: 'Menyalin produk ${source['name']} beserta ${variants.length} varian menjadi $copiedName. Stok, SKU, dan barcode salinan dikosongkan.',
        entityType: 'product',
        entityId: newProductId,
      );
      return newProductId;
    });
  }

  Future<int> deactivateProduct(int id) async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('products',
        columns: ['name'], where: 'id = ?', whereArgs: [id], limit: 1);
      final updated = await txn.update('products', {
        'is_active': 0,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id = ?', whereArgs: [id]);
      if (updated > 0) {
        await ActivityLogRepository.record(
          txn,
          action: 'product_deactivated',
          description: 'Menonaktifkan produk ${rows.isEmpty ? '#$id' : rows.first['name']}.',
          entityType: 'product',
          entityId: id,
        );
      }
      return updated;
    });
  }

  Future<List<Map<String, Object?>>> getStockMovements({String keyword = '', String movementType = 'all'}) async {
    AuthSession.instance.requireCashierOrAdmin('Riwayat stok hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final term = keyword.trim();
    final where = <String>[];
    final args = <Object?>[];
    if (term.isNotEmpty) {
      where.add('(p.name LIKE ? OR p.sku LIKE ? OR v.name LIKE ? OR v.sku LIKE ? OR v.barcode LIKE ? OR sm.notes LIKE ? OR sm.reference_type LIKE ?)');
      final pattern = '%$term%';
      args.addAll([pattern, pattern, pattern, pattern, pattern, pattern, pattern]);
    }
    if (movementType != 'all') {
      where.add('sm.movement_type = ?');
      args.add(movementType);
    }
    return db.rawQuery('''
      SELECT sm.*, p.name AS product_name, p.sku AS product_sku, p.unit AS product_unit,
        v.name AS variant_name, v.sku AS variant_sku, v.barcode AS variant_barcode
      FROM stock_movements sm
      JOIN products p ON p.id = sm.product_id
      LEFT JOIN product_variants v ON v.id = sm.variant_id
      ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY sm.created_at DESC, sm.id DESC
      LIMIT 300
    ''', args);
  }

  /// Riwayat wadah kemasan terpisah agar kuantitasnya tidak menggandakan
  /// pergerakan stok satuan dasar pada audit stok umum.
  Future<List<Map<String, Object?>>> getPackageEvents({String keyword = ''}) async {
    AuthSession.instance.requireCashierOrAdmin('Riwayat kemasan hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final term = keyword.trim();
    final where = <String>[];
    final args = <Object?>[];
    if (term.isNotEmpty) {
      where.add('(p.name LIKE ? OR p.sku LIKE ? OR pe.event_type LIKE ? OR pe.notes LIKE ? OR pe.reference_type LIKE ?)');
      final pattern = '%$term%';
      args.addAll([pattern, pattern, pattern, pattern, pattern]);
    }
    return db.rawQuery('''
      SELECT pe.*, p.name AS product_name, p.sku AS product_sku,
        CASE WHEN p.package_tracking_enabled=1 THEN COALESCE(p.base_unit_name,p.unit) ELSE p.unit END AS product_unit, c.package_size,
        c.status AS current_container_status
      FROM product_package_events pe
      JOIN products p ON p.id = pe.product_id
      LEFT JOIN product_package_containers c ON c.id = pe.container_id
      ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY pe.created_at DESC, pe.id DESC
      LIMIT 300
    ''', args);
  }

  Future<List<Map<String, Object?>>> getStockHistory(int productId) async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT sm.*, v.name AS variant_name
      FROM stock_movements sm
      LEFT JOIN product_variants v ON v.id = sm.variant_id
      WHERE sm.product_id = ?
      ORDER BY sm.id DESC
    ''', [productId]);
  }

  Future<List<Map<String, Object?>>> getCostBatches(int productId) async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT b.*, p.invoice_number
      FROM inventory_cost_batches b
      LEFT JOIN purchases p ON p.id = b.purchase_id
      WHERE b.product_id = ?
      ORDER BY b.received_at DESC, b.id DESC
    ''', [productId]);
  }

  Future<int> countLowStock() async {
    AuthSession.instance.requireAdmin('Pengelolaan stok dan produk hanya dapat diakses Admin.');
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS total FROM products WHERE is_active = 1 AND track_stock = 1 AND stock <= minimum_stock',
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<void> _ensureVariantIdentifiersAvailable(
    DatabaseExecutor txn, {
    String? sku,
    String? barcode,
    int? exceptVariantId,
  }) async {
    if (sku != null) {
      final productMatches = await txn.query('products', columns: ['id'], where: 'sku = ?', whereArgs: [sku], limit: 1);
      final variantWhere = exceptVariantId == null ? 'sku = ?' : 'sku = ? AND id != ?';
      final variantArgs = exceptVariantId == null ? <Object?>[sku] : <Object?>[sku, exceptVariantId];
      final variantMatches = await txn.query('product_variants', columns: ['id'], where: variantWhere, whereArgs: variantArgs, limit: 1);
      if (productMatches.isNotEmpty || variantMatches.isNotEmpty) {
        throw StateError('SKU sudah digunakan produk atau varian lain.');
      }
    }
    if (barcode != null) {
      final productMatches = await txn.query('products', columns: ['id'], where: 'barcode = ?', whereArgs: [barcode], limit: 1);
      final variantWhere = exceptVariantId == null ? 'barcode = ?' : 'barcode = ? AND id != ?';
      final variantArgs = exceptVariantId == null ? <Object?>[barcode] : <Object?>[barcode, exceptVariantId];
      final variantMatches = await txn.query('product_variants', columns: ['id'], where: variantWhere, whereArgs: variantArgs, limit: 1);
      if (productMatches.isNotEmpty || variantMatches.isNotEmpty) {
        throw StateError('Barcode sudah digunakan produk atau varian lain.');
      }
    }
  }

  String? _nullable(String? value) {
    final text = value?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}
