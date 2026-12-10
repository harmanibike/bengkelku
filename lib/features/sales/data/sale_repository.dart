import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/auth/activity_log_repository.dart';
import '../../../core/auth/auth_session.dart';
import '../../../core/notifications/stock_reminder_notification_service.dart';
import '../../settings/data/sync_outbox_repository.dart';
import '../../products/data/product_package_allocation_repository.dart';

class SaleRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<void> _awardLoyaltyPoints(
    Transaction txn, {
    required int saleId,
    required int? customerId,
    required int eligibleAmount,
    required String description,
  }) async {
    if (customerId == null || eligibleAmount <= 0) return;
    final settingsRows = await txn.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key = ?',
      whereArgs: ['loyalty_program_settings'],
      limit: 1,
    );
    if (settingsRows.isEmpty) return;
    try {
      final decoded = jsonDecode(settingsRows.first['setting_value']?.toString() ?? '');
      if (decoded is! Map || decoded['enabled'] != true) return;
      final spend = decoded['spendAmountPerPoint'];
      if (spend is! num || spend <= 0) return;
      final points = eligibleAmount ~/ spend.toInt();
      if (points <= 0) return;
      final existing = await txn.query(
        'loyalty_point_ledger',
        columns: ['id'],
        where: 'reference_type = ? AND reference_id = ? AND entry_type = ?',
        whereArgs: ['sale', saleId, 'earn'],
        limit: 1,
      );
      if (existing.isNotEmpty) return;
      await txn.insert('loyalty_point_ledger', {
        'customer_id': customerId,
        'sale_id': saleId,
        'reference_type': 'sale',
        'reference_id': saleId,
        'entry_type': 'earn',
        'points': points,
        'eligible_amount': eligibleAmount,
        'description': description,
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (_) {
      // Pengaturan loyalty yang belum valid tidak boleh menggagalkan transaksi.
    }
  }

  Future<List<Map<String, Object?>>> getSellableProducts({String keyword = ''}) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses penjualan.');
    final db = await _db;
    final term = keyword.trim();
    final products = await db.query(
      'products',
      where: term.isEmpty
          ? 'is_active = 1'
          : 'is_active = 1 AND (name LIKE ? OR sku LIKE ? OR barcode LIKE ?)',
      whereArgs: term.isEmpty ? null : ['%$term%', '%$term%', '%$term%'],
      orderBy: 'name COLLATE NOCASE ASC',
    );
    final variants = await db.rawQuery('''
      SELECT
        p.id AS id,
        v.id AS variant_id,
        p.name || ' - ' || v.name AS name,
        p.name AS parent_name,
        p.category AS category,
        p.image_path AS image_path,
        p.unit AS unit,
        v.sku AS sku,
        v.barcode AS barcode,
        v.selling_price AS selling_price,
        v.stock AS stock,
        v.track_stock AS track_stock,
        v.is_active AS is_active
      FROM product_variants v
      JOIN products p ON p.id = v.product_id
      WHERE p.is_active = 1 AND v.is_active = 1
        ${term.isEmpty ? '' : 'AND (p.name LIKE ? OR v.name LIKE ? OR v.sku LIKE ? OR v.barcode LIKE ?)'}
      ORDER BY p.name COLLATE NOCASE ASC, v.name COLLATE NOCASE ASC
    ''', term.isEmpty ? [] : ['%$term%', '%$term%', '%$term%', '%$term%']);
    return [...products, ...variants];
  }

  Future<List<Map<String, Object?>>> getHeldTransactions() async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses transaksi kasir.');
    final db = await _db;
    return db.query('held_sales', orderBy: 'created_at ASC, id ASC');
  }

  Future<int> holdTransaction({
    required List<Map<String, Object?>> items,
    String buyerName = '',
  }) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses transaksi kasir.');
    if (items.isEmpty) throw ArgumentError('Keranjang masih kosong.');
    final db = await _db;
    return db.insert('held_sales', {
      'buyer_name': buyerName.trim(),
      'items_json': jsonEncode(items),
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<void> deleteHeldTransaction(int id) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses transaksi kasir.');
    final db = await _db;
    await db.delete('held_sales', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> checkout({
    required List<Map<String, Object?>> items,
    required int paid,
    String? paymentMethod,
    int? customerId,
    String? customerName,
    int discount = 0,
    String? notes,
    int walletPayment = 0,
  }) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses penjualan.');
    if (items.isEmpty) throw ArgumentError('Keranjang masih kosong.');
    if (paid < 0 || walletPayment < 0) throw ArgumentError('Pembayaran tidak valid.');

    // Gabungkan baris produk yang sama sebelum memeriksa stok.
    // Ini mencegah stok diperiksa berulang terhadap angka stok awal yang sama.
    final mergedItems = <String, Map<String, Object?>>{};
    for (final item in items) {
      final productId = item['product_id'] as int;
      final variantId = item['variant_id'] as int?;
      final quantity = item['quantity'] as int;
      final unitPrice = item['unit_price'] as int;
      if (quantity <= 0) {
        throw ArgumentError('Jumlah barang harus lebih dari nol.');
      }
      if (unitPrice < 0) {
        throw ArgumentError('Harga jual tidak valid.');
      }

      final key = '$productId:${variantId ?? 0}';
      final existing = mergedItems[key];
      if (existing == null) {
        mergedItems[key] = {
          'product_id': productId,
          'variant_id': variantId,
          'product_name': item['product_name'] ?? item['name'],
          'quantity': quantity,
          'unit_price': unitPrice,
        };
      } else {
        if (existing['unit_price'] != unitPrice) {
          throw ArgumentError('Harga varian yang sama tidak boleh berbeda dalam satu transaksi.');
        }
        existing['quantity'] = (existing['quantity'] as int) + quantity;
      }
    }

    final db = await _db;
    final saleId = await db.transaction((txn) async {
      final settingRows = await txn.query('app_settings', columns: ['setting_value'], where: 'setting_key = ?', whereArgs: ['purchase_cost_method'], limit: 1);
      final configuredMethod = settingRows.isEmpty ? 'weighted_average' : settingRows.first['setting_value']?.toString();
      final useBatchCost = configuredMethod == 'per_batch';
      var subtotal = 0;
      final checkedItems = <Map<String, Object?>>[];

      for (final item in mergedItems.values) {
        final productId = item['product_id'] as int;
        final quantity = item['quantity'] as int;
        if (quantity <= 0) throw ArgumentError('Jumlah barang harus lebih dari nol.');

        final rows = await txn.query(
          'products',
          where: 'id = ? AND is_active = 1',
          whereArgs: [productId],
          limit: 1,
        );
        if (rows.isEmpty) throw StateError('Produk tidak ditemukan atau nonaktif.');
        final product = rows.first;
        final variantId = item['variant_id'] as int?;
        Map<String, Object?> owner = product;
        var ownerTable = 'products';
        var ownerId = productId;
        if (variantId != null) {
          final variants = await txn.query(
            'product_variants',
            where: 'id = ? AND product_id = ? AND is_active = 1',
            whereArgs: [variantId, productId],
            limit: 1,
          );
          if (variants.isEmpty) throw StateError('Varian produk tidak ditemukan atau nonaktif.');
          owner = variants.first;
          ownerTable = 'product_variants';
          ownerId = variantId;
        }
        final tracksStock = (owner['track_stock'] as int? ?? 1) == 1;
        final stockBefore = owner['stock'] as int? ?? 0;
        if (tracksStock && stockBefore < quantity) {
          final label = item['product_name']?.toString() ?? product['name']?.toString() ?? 'Produk';
          throw StateError('Stok $label tidak cukup. Tersedia: $stockBefore.');
        }
        final unitPrice = item['unit_price'] as int;
        if (unitPrice < 0) throw ArgumentError('Harga jual tidak valid.');
        final lineTotal = unitPrice * quantity;
        subtotal += lineTotal;
        checkedItems.add({
          'product': product,
          'owner': owner,
          'owner_table': ownerTable,
          'owner_id': ownerId,
          'variant_id': variantId,
          'product_name': item['product_name'] ?? owner['name'] ?? product['name'],
          'quantity': quantity,
          'unit_price': unitPrice,
          'subtotal': lineTotal,
          'stock_before': stockBefore,
          'tracks_stock': tracksStock,
        });
      }

      if (discount < 0 || discount > subtotal) {
        throw ArgumentError('Diskon harus antara Rp0 dan subtotal.');
      }
      final total = subtotal - discount;
      if (walletPayment > total) {
        throw ArgumentError('Pembayaran dari saldo melebihi total transaksi.');
      }
      // Saldo pelanggan mengurangi tagihan terlebih dahulu. Uang tunai
      // hanya digunakan untuk melunasi sisanya; kelebihan tunai menjadi
      // kembalian, bukan dianggap sebagai pembayaran tambahan.
      final cashDue = total - walletPayment;
      final appliedPayment = paid.clamp(0, cashDue).toInt();
      final totalPaid = appliedPayment + walletPayment;
      if (totalPaid < total && customerId == null) {
        throw ArgumentError('Pilih pelanggan untuk transaksi belum lunas.');
      }
      if (walletPayment > 0 && customerId == null) {
        throw ArgumentError('Pilih pelanggan terdaftar untuk menggunakan saldo deposit.');
      }
      final change = paid > cashDue ? paid - cashDue : 0;
      final paymentStatus = totalPaid >= total ? 'paid' : (totalPaid > 0 ? 'partial' : 'unpaid');
      final now = DateTime.now();
      final invoiceDate =
          '${now.year.toString().substring(2)}'
          '${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      // Nomor invoice baru dibuat singkat sejak transaksi disimpan:
      // INV-YYMMDD-0001. Hitung transaksi pada tanggal yang sama di dalam
      // database transaction agar nomor berurutan dan tidak bentrok.
      final invoiceCountRows = await txn.rawQuery(
        'SELECT COUNT(*) AS total FROM sales WHERE invoice_number LIKE ?',
        ['INV-$invoiceDate-%'],
      );
      final dailySequence =
          ((invoiceCountRows.first['total'] as num?)?.toInt() ?? 0) + 1;
      final invoice =
          'INV-$invoiceDate-${dailySequence.toString().padLeft(4, '0')}';

      var savedCustomerName = customerName?.trim().isNotEmpty == true ? customerName!.trim() : 'Pelanggan Umum';
      if (customerId != null) {
        final customer = await txn.query('customers', columns: ['id', 'name'], where: 'id = ?', whereArgs: [customerId], limit: 1);
        if (customer.isEmpty) throw StateError('Pelanggan tidak ditemukan.');
        savedCustomerName = customer.first['name']?.toString() ?? savedCustomerName;
      }

      final saleId = await txn.insert('sales', {
        'invoice_number': invoice,
        'customer_id': customerId,
        'customer_name': savedCustomerName,
        'subtotal': subtotal,
        'discount': discount,
        'tax': 0,
        'total': total,
        'paid': totalPaid,
        'change_amount': change,
        'payment_method': walletPayment > 0 && appliedPayment > 0 ? 'Saldo Deposit + ${paymentMethod ?? 'cash'}' : walletPayment > 0 ? 'Saldo Deposit Pelanggan' : paymentMethod ?? 'cash',
        'payment_status': paymentStatus,
        'transaction_date': now.toIso8601String(),
        'notes': notes,
      });

      await ActivityLogRepository.record(
        txn,
        action: 'sale_created',
        description: 'Membuat penjualan $invoice dengan total Rp$subtotal.',
        entityType: 'sale',
        entityId: saleId,
      );
      for (final item in checkedItems) {
        final product = item['product'] as Map<String, Object?>;
        final quantity = item['quantity'] as int;
        final unitPrice = item['unit_price'] as int;
        final lineTotal = item['subtotal'] as int;
        final variantId = item['variant_id'] as int?;
        final owner = item['owner'] as Map<String, Object?>;
        final ownerTable = item['owner_table'] as String;
        final ownerId = item['owner_id'] as int;
        final saleItemId = await txn.insert('sale_items', {
          'sale_id': saleId,
          'product_id': product['id'],
          'variant_id': variantId,
          'product_name': item['product_name'],
          'quantity': quantity,
          'unit_price': unitPrice,
          'purchase_price': owner['purchase_price'] ?? product['purchase_price'] ?? 0,
          'discount': 0,
          'subtotal': lineTotal,
        });

        if (item['tracks_stock'] == true) {
          if (variantId == null) {
            await ProductPackageAllocationRepository.consumeForSale(
              txn,
              productId: product['id'] as int,
              saleId: saleId,
              saleItemId: saleItemId,
              quantity: quantity,
              stockBefore: item['stock_before'] as int,
              createdAt: now.toIso8601String(),
            );
          }
          final batchCost = await _consumeCostBatches(
            txn,
            productId: product['id'] as int,
            variantId: variantId,
            saleId: saleId,
            saleItemId: saleItemId,
            quantity: quantity,
          );
          if (useBatchCost) {
            await txn.update('sale_items', {'purchase_price': batchCost},
              where: 'id = ?', whereArgs: [saleItemId]);
          }
          final before = item['stock_before'] as int;
          final after = before - quantity;
          await txn.update(ownerTable, {
            'stock': after,
            'updated_at': now.toIso8601String(),
          }, where: 'id = ?', whereArgs: [ownerId]);
          await txn.insert('stock_movements', {
            'product_id': product['id'],
            'variant_id': variantId,
            'movement_type': 'out',
            'quantity': quantity,
            'stock_before': before,
            'stock_after': after,
            'reference_type': 'sale',
            'reference_id': saleId,
            'notes': 'Penjualan $invoice',
            'created_at': now.toIso8601String(),
          });
        }
      }

      if (walletPayment > 0) {
        final walletRows = await txn.rawQuery(
          'SELECT balance_after FROM customer_wallet_ledger WHERE customer_id = ? ORDER BY id DESC LIMIT 1',
          [customerId],
        );
        final walletBalance = walletRows.isEmpty ? 0 : (walletRows.first['balance_after'] as num?)?.toInt() ?? 0;
        if (walletPayment > walletBalance) {
          throw StateError('Saldo pelanggan tidak mencukupi. Saldo tersedia Rp$walletBalance.');
        }
        await txn.insert('customer_wallet_ledger', {
          'customer_id': customerId,
          'entry_type': 'sale_payment',
          'amount': walletPayment,
          'balance_after': walletBalance - walletPayment,
          'description': 'Pembayaran penjualan $invoice',
          'reference_type': 'sale',
          'reference_id': saleId,
          'payment_method': 'customer_wallet',
          'created_by_id': AuthSession.instance.userId,
          'created_by_name': AuthSession.instance.displayName,
          'created_at': now.toIso8601String(),
        });
      }
      if (appliedPayment > 0) {
        await txn.insert('cash_transactions', {
          'transaction_type': 'income',
          'category': 'Penjualan',
          'description': 'Pembayaran penjualan $invoice',
          'amount': appliedPayment,
          'reference_type': 'sale',
          'reference_id': saleId,
          'payment_method': paymentMethod ?? 'cash',
          'transaction_date': now.toIso8601String(),
        });
      }
      if (paymentStatus == 'paid') {
        await _awardLoyaltyPoints(
          txn,
          saleId: saleId,
          customerId: customerId,
          eligibleAmount: total,
          description: 'Poin dari penjualan $invoice',
        );
      }

      // Only Client mode creates outbound events. The sale and its snapshot
      // are committed atomically so a process crash cannot lose the sync job.
      final deviceModeRows = await txn.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: ['device_mode'],
        limit: 1,
      );
      if (deviceModeRows.isNotEmpty &&
          deviceModeRows.first['setting_value'] == 'client') {
        final saleRows = await txn.query(
          'sales',
          where: 'id = ?',
          whereArgs: [saleId],
          limit: 1,
        );
        final saleItems = await txn.query(
          'sale_items',
          where: 'sale_id = ?',
          whereArgs: [saleId],
          orderBy: 'id ASC',
        );
        if (saleRows.isEmpty) {
          throw StateError('Snapshot penjualan untuk sinkronisasi tidak ditemukan.');
        }
        await SyncOutboxRepository().enqueue(
          txn,
          eventId: 'sale:$invoice',
          entityType: 'sale',
          entityId: saleId,
          operation: 'create',
          payload: {
            'schema_version': 1,
            'sale': saleRows.single,
            'items': saleItems,
          },
        );
      }
      return saleId;
    });
    await StockReminderNotificationService.instance.syncStockReminder();
    return saleId;
  }

  Future<int> _consumeCostBatches(
    Transaction txn, {
    required int productId,
    int? variantId,
    required int saleId,
    required int saleItemId,
    required int quantity,
  }) async {
    final batches = await txn.query(
      'inventory_cost_batches',
      where: 'product_id = ? AND ${variantId == null ? 'variant_id IS NULL' : 'variant_id = ?'} AND quantity_remaining > 0',
      whereArgs: variantId == null ? [productId] : [productId, variantId],
      orderBy: 'received_at ASC, id ASC',
    );
    var remaining = quantity;
    var totalCost = 0;
    for (final batch in batches) {
      if (remaining <= 0) break;
      final available = batch['quantity_remaining'] as int? ?? 0;
      if (available <= 0) continue;
      final take = available < remaining ? available : remaining;
      final unitCost = batch['unit_cost'] as int? ?? 0;
      await txn.update('inventory_cost_batches', {
        'quantity_remaining': available - take,
      }, where: 'id = ?', whereArgs: [batch['id']]);
      await txn.insert('sale_batch_allocations', {
        'sale_id': saleId,
        'sale_item_id': saleItemId,
        'batch_id': batch['id'],
        'quantity': take,
        'unit_cost': unitCost,
        'created_at': DateTime.now().toIso8601String(),
      });
      totalCost += take * unitCost;
      remaining -= take;
    }
    if (remaining > 0) {
      throw StateError(
        'Saldo batch biaya produk tidak mencukupi. Kekurangan $remaining unit. Periksa stok batch sebelum mengaktifkan metode per batch.',
      );
    }
    return (totalCost / quantity).round();
  }

  /// Mencatat pembayaran susulan untuk penjualan yang masih memiliki piutang.
  Future<int> addSalePayment({required int id, required int amount, String? paymentMethod}) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses pembayaran.');
    if (amount <= 0) throw ArgumentError('Jumlah pembayaran harus lebih dari nol.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('sales', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Transaksi penjualan tidak ditemukan.');
      final sale = rows.first;
      final status = sale['payment_status']?.toString() ?? 'paid';
      if (status == 'cancelled') throw StateError('Transaksi yang dibatalkan tidak dapat menerima pembayaran.');
      final total = sale['total'] as int? ?? 0;
      final paidBefore = sale['paid'] as int? ?? 0;
      final returnRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(total_amount), 0) AS returned_amount,
               COALESCE(SUM(refunded_amount), 0) AS refunded_amount
        FROM sale_returns
        WHERE sale_id = ?
      ''', [id]);
      final returnedAmount = returnRows.first['returned_amount'] as int? ?? 0;
      final refundedAmount = returnRows.first['refunded_amount'] as int? ?? 0;
      final effectiveTotal = total - returnedAmount + refundedAmount;
      final remaining = effectiveTotal - paidBefore;
      if (remaining <= 0) throw StateError('Transaksi ini sudah lunas setelah memperhitungkan retur.');
      if (amount > remaining) throw ArgumentError('Pembayaran melebihi sisa tagihan $remaining.');
      final paidAfter = paidBefore + amount;
      final nextStatus = paidAfter >= effectiveTotal ? 'paid' : 'partial';
      final now = DateTime.now().toIso8601String();
      await txn.update('sales', {
        'paid': paidAfter,
        'payment_status': nextStatus,
        'payment_method': paymentMethod ?? sale['payment_method'] ?? 'cash',
      }, where: 'id = ?', whereArgs: [id]);
      if (nextStatus == 'paid') {
        await _awardLoyaltyPoints(
          txn,
          saleId: id,
          customerId: sale['customer_id'] as int?,
          eligibleAmount: effectiveTotal,
          description: 'Poin dari pelunasan penjualan ${sale['invoice_number'] ?? id}',
        );
      }
      await ActivityLogRepository.record(
        txn,
        action: 'sale_payment',
        description: 'Mencatat pembayaran penjualan ${sale['invoice_number'] ?? id} sebesar Rp$amount.',
        entityType: 'sale',
        entityId: id,
      );
      await txn.insert('cash_transactions', {
        'transaction_type': 'income',
        'category': 'Pembayaran Piutang Penjualan',
        'description': 'Pembayaran susulan penjualan ${sale['invoice_number'] ?? id}',
        'amount': amount,
        'reference_type': 'sale_payment',
        'reference_id': id,
        'payment_method': paymentMethod ?? 'cash',
        'transaction_date': now,
      });
      return paidAfter;
    });
  }

  Future<int> addSaleWalletPayment({required int id, required int amount}) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses pembayaran.');
    if (amount <= 0) throw ArgumentError('Jumlah pembayaran harus lebih dari nol.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('sales', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Transaksi penjualan tidak ditemukan.');
      final sale = rows.first;
      if (sale['payment_status'] == 'cancelled') throw StateError('Penjualan yang dibatalkan tidak dapat menerima pembayaran.');
      final customerId = sale['customer_id'] as int?;
      if (customerId == null) throw StateError('Saldo hanya dapat digunakan oleh pelanggan terdaftar.');
      final returnRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(total_amount), 0) AS returned_amount,
               COALESCE(SUM(refunded_amount), 0) AS refunded_amount
        FROM sale_returns WHERE sale_id = ?
      ''', [id]);
      final effectiveTotal = (sale['total'] as num? ?? 0).toInt()
          - (returnRows.first['returned_amount'] as num? ?? 0).toInt()
          + (returnRows.first['refunded_amount'] as num? ?? 0).toInt();
      final paidBefore = (sale['paid'] as num?)?.toInt() ?? 0;
      final remaining = effectiveTotal - paidBefore;
      if (remaining <= 0) throw StateError('Penjualan ini sudah lunas.');
      if (amount > remaining) throw ArgumentError('Pembayaran melebihi sisa tagihan.');
      final walletRows = await txn.rawQuery(
        'SELECT balance_after FROM customer_wallet_ledger WHERE customer_id = ? ORDER BY id DESC LIMIT 1',
        [customerId],
      );
      final balance = walletRows.isEmpty ? 0 : (walletRows.first['balance_after'] as num?)?.toInt() ?? 0;
      if (amount > balance) throw StateError('Saldo pelanggan tidak mencukupi. Saldo tersedia Rp$balance.');
      final nextBalance = balance - amount;
      final paidAfter = paidBefore + amount;
      final nextStatus = paidAfter >= effectiveTotal ? 'paid' : 'partial';
      final now = DateTime.now().toIso8601String();
      await txn.update('sales', {
        'paid': paidAfter, 'payment_status': nextStatus, 'payment_method': 'customer_wallet',
      }, where: 'id = ?', whereArgs: [id]);
      await txn.insert('customer_wallet_ledger', {
        'customer_id': customerId, 'entry_type': 'sale_payment', 'amount': amount,
        'balance_after': nextBalance, 'description': 'Pembayaran penjualan ${sale['invoice_number'] ?? id}',
        'reference_type': 'sale', 'reference_id': id, 'payment_method': 'customer_wallet',
        'created_by_id': AuthSession.instance.userId, 'created_by_name': AuthSession.instance.displayName,
        'created_at': now,
      });
      if (nextStatus == 'paid') {
        await _awardLoyaltyPoints(
          txn, saleId: id, customerId: customerId, eligibleAmount: effectiveTotal,
          description: 'Poin dari pelunasan penjualan ${sale['invoice_number'] ?? id}',
        );
      }
      await ActivityLogRepository.record(txn, action: 'sale_wallet_payment',
        description: 'Membayar penjualan ${sale['invoice_number'] ?? id} sebesar Rp$amount dari saldo pelanggan.',
        entityType: 'sale', entityId: id);
      return paidAfter;
    });
  }

  /// Membatalkan penjualan tanpa menghapus nota atau riwayat kas.
  /// Stok dibalik berdasarkan pergerakan stok asli dari transaksi tersebut.
  Future<int> cancelSale({required int id, String? reason}) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat membatalkan penjualan.');
    final db = await _db;
    return db.transaction((txn) async {
      final sales = await txn.query(
        'sales',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (sales.isEmpty) {
        throw StateError('Transaksi penjualan tidak ditemukan.');
      }

      final sale = sales.first;
      final status = sale['payment_status']?.toString() ?? 'paid';
      if (status == 'cancelled') {
        throw StateError('Transaksi ini sudah pernah dibatalkan.');
      }
      if (!['paid', 'partial', 'unpaid'].contains(status)) {
        throw StateError('Status transaksi tidak dapat dibatalkan.');
      }

      final existingReturns = await txn.rawQuery(
        'SELECT COUNT(*) AS total FROM sale_returns WHERE sale_id = ?',
        [id],
      );
      if ((existingReturns.first['total'] as int? ?? 0) > 0) {
        throw StateError('Nota yang sudah memiliki retur tidak dapat dibatalkan seluruhnya.');
      }

      final total = sale['total'] as int? ?? 0;
      if (total <= 0) {
        throw StateError('Total transaksi tidak valid untuk pembatalan.');
      }

      final invoice = sale['invoice_number']?.toString() ?? 'ID-$id';
      final movements = await txn.query(
        'stock_movements',
        where: "reference_type = 'sale' AND reference_id = ? AND movement_type = 'out'",
        whereArgs: [id],
        orderBy: 'id ASC',
      );
      final now = DateTime.now().toIso8601String();
      await ProductPackageAllocationRepository.restoreSaleAllocations(
        txn, saleId: id, createdAt: now,
      );
      final batchAllocations = await txn.query(
        'sale_batch_allocations',
        where: 'sale_id = ?',
        whereArgs: [id],
      );
      for (final allocation in batchAllocations) {
        final batchId = allocation['batch_id'] as int;
        final used = allocation['quantity'] as int? ?? 0;
        if (used > 0) {
          final batches = await txn.query(
            'inventory_cost_batches',
            columns: ['id'],
            where: 'id = ?',
            whereArgs: [batchId],
            limit: 1,
          );
          if (batches.isEmpty) {
            throw StateError(
              'Batch biaya asal tidak ditemukan. Pembatalan penjualan dihentikan agar stok tidak salah.',
            );
          }
          final updated = await txn.rawUpdate(
            'UPDATE inventory_cost_batches SET quantity_remaining = quantity_remaining + ? WHERE id = ?',
            [used, batchId],
          );
          if (updated != 1) {
            throw StateError(
              'Batch biaya asal gagal dipulihkan. Pembatalan penjualan dihentikan.',
            );
          }
        }
      }

      final legacySaleItems = batchAllocations.isEmpty
          ? await txn.query('sale_items', where: 'sale_id = ?', whereArgs: [id])
          : const <Map<String, Object?>>[];
      for (final movement in movements) {
        final productId = movement['product_id'] as int;
        final quantity = movement['quantity'] as int? ?? 0;
        if (quantity <= 0) continue;

        final variantId = (movement['variant_id'] as num?)?.toInt();
        if (batchAllocations.isEmpty) {
          final matchingItems = legacySaleItems.where(
            (item) => item['product_id'] == productId &&
                ((item['variant_id'] as num?)?.toInt() == variantId),
          );
          final unitCost = matchingItems.isEmpty
              ? 0
              : matchingItems.first['purchase_price'] as int? ?? 0;
          await txn.insert('inventory_cost_batches', {
            'product_id': productId,
            'variant_id': variantId,
            'batch_code': 'CANCEL-$id-$productId-${variantId ?? 0}',
            'quantity_received': quantity,
            'quantity_remaining': quantity,
            'unit_cost': unitCost,
            'received_at': now,
            'notes': 'Stok kembali dari pembatalan penjualan lama',
          });
        }

        final ownerTable = variantId == null ? 'products' : 'product_variants';
        final ownerRows = await txn.query(
          ownerTable,
          columns: ['id', 'stock'],
          where: 'id = ?',
          whereArgs: [variantId ?? productId],
          limit: 1,
        );
        if (ownerRows.isEmpty) {
          throw StateError(
            'Produk/varian dari transaksi $invoice tidak ditemukan. Pembatalan dihentikan agar stok tidak salah.',
          );
        }

        final before = (ownerRows.first['stock'] as num?)?.toInt() ?? 0;
        final after = before + quantity;
        await txn.update(
          ownerTable,
          {'stock': after, 'updated_at': now},
          where: 'id = ?',
          whereArgs: [variantId ?? productId],
        );
        await txn.insert('stock_movements', {
          'product_id': productId,
          'variant_id': variantId,
          'movement_type': 'in',
          'quantity': quantity,
          'stock_before': before,
          'stock_after': after,
          'reference_type': 'sale_cancel',
          'reference_id': id,
          'notes': 'Pembatalan penjualan $invoice',
          'created_at': now,
        });
      }

      final cleanReason = reason?.trim();
      final cashPaidRows = await txn.rawQuery('''
        SELECT LOWER(COALESCE(payment_method, 'cash')) AS payment_method,
          SUM(amount) AS total
        FROM cash_transactions
        WHERE reference_id = ? AND reference_type IN ('sale', 'sale_payment')
          AND transaction_type = 'income'
        GROUP BY LOWER(COALESCE(payment_method, 'cash'))
      ''', [id]);
      final walletPaidRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(amount), 0) AS total
        FROM customer_wallet_ledger
        WHERE reference_type = 'sale' AND reference_id = ? AND entry_type = 'sale_payment'
      ''', [id]);
      final walletRefund = (walletPaidRows.first['total'] as num?)?.toInt() ?? 0;
      final customerId = sale['customer_id'] as int?;
      if (walletRefund > 0 && customerId == null) {
        throw StateError(
          'Pelanggan asal tidak ditemukan untuk mengembalikan pembayaran saldo. Pembatalan dibatalkan agar saldo pelanggan tidak hilang.',
        );
      }
      if (walletRefund > 0 && customerId != null) {
        final balanceRows = await txn.rawQuery(
          'SELECT balance_after FROM customer_wallet_ledger WHERE customer_id = ? ORDER BY id DESC LIMIT 1',
          [customerId],
        );
        final balance = balanceRows.isEmpty ? 0 : (balanceRows.first['balance_after'] as num?)?.toInt() ?? 0;
        await txn.insert('customer_wallet_ledger', {
          'customer_id': customerId, 'entry_type': 'refund', 'amount': walletRefund,
          'balance_after': balance + walletRefund,
          'description': 'Pengembalian saldo dari pembatalan penjualan $invoice',
          'reference_type': 'sale_cancel', 'reference_id': id,
          'payment_method': 'customer_wallet',
          'created_by_id': AuthSession.instance.userId,
          'created_by_name': AuthSession.instance.displayName,
          'created_at': now,
        });
      }
      for (final payment in cashPaidRows) {
        final refundAmount = (payment['total'] as num?)?.toInt() ?? 0;
        if (refundAmount <= 0) continue;
        await txn.insert('cash_transactions', {
          'transaction_type': 'expense',
          'category': 'Pembatalan Penjualan',
          'description': cleanReason == null || cleanReason.isEmpty
              ? 'Pengembalian pembayaran penjualan $invoice'
              : 'Pengembalian pembayaran penjualan $invoice: $cleanReason',
          'amount': refundAmount,
          'reference_type': 'sale_cancel',
          'reference_id': id,
          'payment_method': payment['payment_method']?.toString() ?? 'cash',
          'transaction_date': now,
        });
      }

      final earnedRows = await txn.query(
        'loyalty_point_ledger',
        where: 'sale_id = ? AND entry_type = ?',
        whereArgs: [id, 'earn'],
        limit: 1,
      );
      if (earnedRows.isNotEmpty) {
        final earned = earnedRows.first;
        final points = earned['points'] as int? ?? 0;
        if (points > 0) {
          await txn.insert('loyalty_point_ledger', {
            'customer_id': earned['customer_id'],
            'sale_id': id,
            'reference_type': 'sale_cancel',
            'reference_id': id,
            'entry_type': 'cancel',
            'points': -points,
            'eligible_amount': earned['eligible_amount'] ?? 0,
            'description': 'Pembatalan poin dari penjualan $invoice',
            'created_at': now,
          });
        }
      }

      await ActivityLogRepository.record(
        txn,
        action: 'sale_cancelled',
        description: 'Membatalkan penjualan $invoice.',
        entityType: 'sale',
        entityId: id,
      );
      return txn.update(
        'sales',
        {'payment_status': 'cancelled'},
        where: 'id = ? AND payment_status = ?',
        whereArgs: [id, status],
      );
    });
  }

  /// Menghapus penjualan percobaan yang belum menerima pembayaran.
  /// Penjualan yang punya retur, pembayaran, saldo, poin, atau arsip ditolak.
  Future<int> deleteDummySale(int id) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat menghapus transaksi.');
    final db = await _db;
    final deleted = await db.transaction((txn) async {
      final rows = await txn.query('sales', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Transaksi penjualan tidak ditemukan.');
      final sale = rows.first;
      if ((sale['paid'] as num? ?? 0) != 0 ||
          (sale['payment_status']?.toString() != 'unpaid')) {
        throw StateError('Hanya transaksi dummy yang belum menerima pembayaran yang dapat dihapus.');
      }

      Future<void> ensureNoRows(String table, String where, List<Object?> args, String label) async {
        final found = await txn.query(table, columns: ['id'], where: where, whereArgs: args, limit: 1);
        if (found.isNotEmpty) throw StateError('Transaksi memiliki $label; penghapusan permanen ditolak.');
      }

      await ensureNoRows('sale_returns', 'sale_id = ?', [id], 'retur');
      await ensureNoRows('cash_transactions', "reference_id = ? AND reference_type IN ('sale', 'sale_payment', 'sale_cancel')", [id], 'catatan kas');
      await ensureNoRows('customer_wallet_ledger', "reference_id = ? AND reference_type IN ('sale', 'sale_cancel')", [id], 'riwayat saldo pelanggan');
      await ensureNoRows('loyalty_point_ledger', 'sale_id = ?', [id], 'riwayat poin');
      await ensureNoRows('receipt_snapshots', "source_type = 'sale' AND source_id = ?", [id], 'arsip nota');

      final movements = await txn.query('stock_movements',
        where: "reference_type = 'sale' AND reference_id = ? AND movement_type = 'out'",
        whereArgs: [id], orderBy: 'id ASC');

      // Pulihkan ledger kemasan sebelum menghapus transaksi dummy.
      await ProductPackageAllocationRepository.restoreSaleAllocations(
        txn, saleId: id, createdAt: DateTime.now().toIso8601String(),
      );

      // Jangan menghapus transaksi bila catatan stok wajib untuk barang
      // terlacak tidak lengkap; stok tidak boleh dipulihkan dengan perkiraan.
      final saleItems = await txn.query('sale_items',
        columns: ['product_id', 'quantity'],
        where: 'sale_id = ?', whereArgs: [id]);
      final expectedTracked = <int, int>{};
      for (final item in saleItems) {
        final productId = (item['product_id'] as num?)?.toInt();
        if (productId == null) {
          throw StateError('Ada barang transaksi yang sudah tidak terhubung ke produk; penghapusan ditolak untuk menjaga audit stok.');
        }
        final productRows = await txn.query('products',
          columns: ['id', 'track_stock'],
          where: 'id = ?', whereArgs: [productId], limit: 1);
        if (productRows.isEmpty) {
          throw StateError('Produk pada transaksi tidak ditemukan; penghapusan ditolak.');
        }
        if ((productRows.first['track_stock'] as num?)?.toInt() == 1) {
          expectedTracked[productId] = (expectedTracked[productId] ?? 0) +
              ((item['quantity'] as num?)?.toInt() ?? 0);
        }
      }
      final movedByProduct = <int, int>{};
      for (final movement in movements) {
        final productId = (movement['product_id'] as num?)?.toInt();
        if (productId == null) continue;
        movedByProduct[productId] = (movedByProduct[productId] ?? 0) +
            ((movement['quantity'] as num?)?.toInt() ?? 0);
      }
      for (final entry in expectedTracked.entries) {
        if ((movedByProduct[entry.key] ?? 0) != entry.value) {
          throw StateError('Catatan pergerakan stok produk ID ${entry.key} tidak lengkap; transaksi tidak dihapus agar stok tidak salah.');
        }
      }

      final allocations = await txn.query('sale_batch_allocations',
        where: 'sale_id = ?', whereArgs: [id]);
      for (final allocation in allocations) {
        final batchId = allocation['batch_id'] as int;
        final quantity = (allocation['quantity'] as num?)?.toInt() ?? 0;
        if (quantity > 0) {
          final batches = await txn.query('inventory_cost_batches',
            columns: ['id'], where: 'id = ?', whereArgs: [batchId], limit: 1);
          if (batches.isEmpty) throw StateError('Batch biaya sudah tidak ditemukan; transaksi tidak dihapus.');
          await txn.rawUpdate(
            'UPDATE inventory_cost_batches SET quantity_remaining = quantity_remaining + ? WHERE id = ?',
            [quantity, batchId],
          );
        }
      }
      for (final movement in movements) {
        final productId = movement['product_id'] as int;
        final quantity = (movement['quantity'] as num?)?.toInt() ?? 0;
        if (quantity <= 0) throw StateError('Riwayat stok tidak valid; transaksi tidak dihapus.');
        final variantId = (movement['variant_id'] as num?)?.toInt();
        final stockTable = variantId == null ? 'products' : 'product_variants';
        final stockId = variantId ?? productId;
        final owners = await txn.query(stockTable,
          columns: ['id', 'stock', if (variantId != null) 'product_id'],
          where: 'id = ?', whereArgs: [stockId], limit: 1);
        if (owners.isEmpty ||
            (variantId != null && (owners.first['product_id'] as num?)?.toInt() != productId)) {
          throw StateError('Produk/varian terkait tidak ditemukan; transaksi tidak dihapus.');
        }
        final before = (owners.first['stock'] as num?)?.toInt() ?? 0;
        await txn.update(stockTable, {
          'stock': before + quantity,
          'updated_at': DateTime.now().toIso8601String(),
        }, where: 'id = ?', whereArgs: [stockId]);
      }

      await txn.delete('stock_movements',
        where: "reference_type = 'sale' AND reference_id = ?", whereArgs: [id]);
      await txn.delete('sale_batch_allocations', where: 'sale_id = ?', whereArgs: [id]);
      await txn.delete('product_package_allocations', where: 'sale_id = ?', whereArgs: [id]);
      await txn.delete('sale_items', where: 'sale_id = ?', whereArgs: [id]);
      final count = await txn.delete('sales', where: 'id = ?', whereArgs: [id]);
      await ActivityLogRepository.record(
        txn,
        action: 'sale_dummy_deleted',
        description: 'Menghapus transaksi penjualan dummy ${sale['invoice_number'] ?? id}.',
        entityType: 'sale',
        entityId: id,
      );
      return count;
    });
    await StockReminderNotificationService.instance.syncStockReminder();
    return deleted;
  }

  /// Menghapus permanen penjualan dummy yang sudah dibatalkan.
  /// Pembatalan sudah mengembalikan stok; metode ini hanya membersihkan
  /// jejak transaksi yang aman dan TIDAK mengubah stok maupun saldo batch.
  Future<int> deleteCancelledDummySale(int id) async {
    AuthSession.instance.requireAdmin('Hanya Admin yang dapat menghapus transaksi.');
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('sales', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Transaksi penjualan tidak ditemukan.');
      final sale = rows.first;
      if (sale['payment_status']?.toString() != 'cancelled') {
        throw StateError('Hanya transaksi berstatus Dibatalkan yang dapat dibersihkan dari daftar ini.');
      }
      if ((sale['paid'] as num? ?? 0) != 0) {
        throw StateError('Transaksi pernah menerima pembayaran; riwayat keuangan harus dipertahankan.');
      }

      Future<void> ensureNoRows(String table, String where, List<Object?> args, String label) async {
        final found = await txn.query(table, columns: ['id'], where: where, whereArgs: args, limit: 1);
        if (found.isNotEmpty) throw StateError('Transaksi memiliki $label; penghapusan permanen ditolak.');
      }

      await ensureNoRows('sale_returns', 'sale_id = ?', [id], 'retur');
      await ensureNoRows('cash_transactions',
        "reference_id = ? AND reference_type IN ('sale', 'sale_payment', 'sale_cancel')", [id], 'catatan kas/pengembalian');
      await ensureNoRows('customer_wallet_ledger',
        "reference_id = ? AND reference_type IN ('sale', 'sale_cancel')", [id], 'riwayat saldo pelanggan');
      await ensureNoRows('loyalty_point_ledger', 'sale_id = ?', [id], 'riwayat poin');
      await ensureNoRows('receipt_snapshots', "source_type = 'sale' AND source_id = ?", [id], 'arsip nota');
      await ensureNoRows('tip_transactions', "source_type = 'sale' AND source_id = ?", [id], 'catatan tip');

      // Status cancelled berarti proses pembatalan telah mengembalikan stok.
      // Karena itu jangan mengulang penambahan stok atau batch di sini.
      await txn.delete('stock_movements',
        where: "reference_id = ? AND reference_type IN ('sale', 'sale_cancel')", whereArgs: [id]);
      await txn.delete('sale_batch_allocations', where: 'sale_id = ?', whereArgs: [id]);
      await txn.delete('product_package_allocations', where: 'sale_id = ?', whereArgs: [id]);
      final count = await txn.delete('sales', where: 'id = ?', whereArgs: [id]);
      await ActivityLogRepository.record(
        txn,
        action: 'cancelled_dummy_sale_deleted',
        description: 'Menghapus riwayat penjualan dummy yang sudah dibatalkan ${sale['invoice_number'] ?? id}.',
        entityType: 'sale',
        entityId: id,
      );
      return count;
    });
  }

  Future<List<Map<String, Object?>>> getSales({
    String keyword = '',
    String? paymentStatus,
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses riwayat penjualan.');
    final db = await _db;
    final term = keyword.trim();
    return db.rawQuery('''
      SELECT sales.*,
             COALESCE(NULLIF(sales.customer_name, ''), customers.name, 'Pelanggan Umum') AS customer_name,
             COALESCE(ret.returned_amount, 0) AS returned_amount,
             COALESCE(ret.refunded_amount, 0) AS refunded_amount,
             MAX(0, sales.total - sales.paid
               - COALESCE(ret.returned_amount, 0)
               + COALESCE(ret.refunded_amount, 0)) AS remaining_amount
      FROM sales
      LEFT JOIN customers ON customers.id = sales.customer_id
      LEFT JOIN (
        SELECT sale_id,
               SUM(total_amount) AS returned_amount,
               SUM(refunded_amount) AS refunded_amount
        FROM sale_returns
        GROUP BY sale_id
      ) ret ON ret.sale_id = sales.id
      WHERE (? = '' OR sales.invoice_number LIKE ?
         OR COALESCE(NULLIF(sales.customer_name, ''), customers.name, '') LIKE ?
         OR COALESCE(sales.notes, '') LIKE ?
         OR EXISTS (
           SELECT 1 FROM sale_items
           WHERE sale_items.sale_id = sales.id
             AND sale_items.product_name LIKE ?
         ))
        AND (? IS NULL OR sales.payment_status = ?)
        AND (? IS NULL OR substr(sales.transaction_date, 1, 10) >= ?)
        AND (? IS NULL OR substr(sales.transaction_date, 1, 10) <= ?)
      ORDER BY sales.transaction_date DESC, sales.id DESC
      LIMIT 200
    ''', [term, '%$term%', '%$term%', '%$term%', '%$term%',
      paymentStatus, paymentStatus,
      fromDate == null ? null : _salesDateKey(fromDate), fromDate == null ? null : _salesDateKey(fromDate),
      toDate == null ? null : _salesDateKey(toDate), toDate == null ? null : _salesDateKey(toDate)]);
  }

  String _salesDateKey(DateTime value) => '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  Future<Map<String, Object?>?> getSaleById(int id) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses detail penjualan.');
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT sales.*, COALESCE(customers.name, 'Pelanggan Umum') AS customer_name,
             customers.phone AS customer_phone
      FROM sales
      LEFT JOIN customers ON customers.id = sales.customer_id
      WHERE sales.id = ?
      LIMIT 1
    ''', [id]);
    if (rows.isEmpty) return null;
    final items = await db.query('sale_items', where: 'sale_id = ?', whereArgs: [id], orderBy: 'id ASC');
    return {...rows.first, 'items': items};
  }

  Future<List<Map<String, Object?>>> getSalePaymentHistory(int id) async {
    AuthSession.instance.requireCashierOrAdmin('Akun Mekanik tidak memiliki akses riwayat pembayaran.');
    final db = await _db;
    return db.rawQuery('''
      SELECT id, transaction_type, amount, category, description, reference_type, reference_id, transaction_date, payment_method, 'cash' AS payment_source
      FROM cash_transactions
      WHERE reference_id = ? AND reference_type IN ('sale', 'sale_payment') AND transaction_type = 'income'
      UNION ALL
      SELECT id, 'income' AS transaction_type, amount, 'Saldo Pelanggan' AS category, description, reference_type, reference_id, created_at AS transaction_date, payment_method, 'wallet' AS payment_source
      FROM customer_wallet_ledger
      WHERE reference_id = ? AND reference_type = 'sale' AND entry_type = 'sale_payment'
      ORDER BY transaction_date ASC, id ASC
    ''', [id, id]);
  }
}
