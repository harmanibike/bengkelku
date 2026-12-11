import 'package:sqflite/sqflite.dart';

import '../../../core/auth/auth_session.dart';

import '../../../core/database/app_database.dart';

class PurchaseReturnRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<List<Map<String, Object?>>> getPurchases() async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT p.id, p.invoice_number, p.purchase_date, p.purchase_type, p.marketplace,
        CASE WHEN p.purchase_type = 'online' THEN COALESCE(NULLIF(p.marketplace, ''), 'Toko online')
          ELSE COALESCE(s.name, 'Pemasok') END AS supplier_name
      FROM purchases p
      LEFT JOIN suppliers s ON s.id = p.supplier_id
      WHERE p.status = 'active' AND EXISTS (SELECT 1 FROM purchase_items pi WHERE pi.purchase_id = p.id)
      ORDER BY p.purchase_date DESC, p.id DESC
    ''');
  }

  Future<List<Map<String, Object?>>> getReturnableItems(int purchaseId) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT pi.id AS purchase_item_id, pi.product_id, pi.variant_id, pi.product_name,
        pi.quantity AS purchased_quantity, pi.quantity_received AS received_quantity, pi.unit_cost,
        CASE WHEN pi.variant_id IS NULL THEN COALESCE(pr.package_tracking_enabled, 0) ELSE 0 END AS package_tracking_enabled,
        CASE WHEN pi.variant_id IS NULL THEN COALESCE(pr.package_size, 0) ELSE 0 END AS package_size,
        COALESCE(pr.package_unit_name, '') AS package_unit_name,
        COALESCE(pr.base_unit_name, '') AS base_unit_name,
        COALESCE((SELECT COUNT(*) FROM product_package_containers pc WHERE pc.source_purchase_id = pi.purchase_id AND pc.source_purchase_item_id = pi.id AND pc.status = 'sealed'), 0) AS source_sealed_packages,
        COALESCE((SELECT SUM(pc.quantity_remaining) FROM product_package_containers pc WHERE pc.source_purchase_id = pi.purchase_id AND pc.source_purchase_item_id = pi.id AND pc.status = 'open'), 0) AS source_open_quantity,
        COALESCE((SELECT SUM(pri.quantity)
          FROM purchase_return_items pri
          JOIN purchase_returns pr ON pr.id = pri.purchase_return_id
          WHERE pri.purchase_item_id = pi.id AND pr.status = 'active'), 0) AS returned_quantity,
        MAX(pi.quantity_received - COALESCE((SELECT SUM(pri.quantity)
          FROM purchase_return_items pri
          JOIN purchase_returns pr ON pr.id = pri.purchase_return_id
          WHERE pri.purchase_item_id = pi.id AND pr.status = 'active'), 0), 0) AS returnable_quantity
      FROM purchase_items pi
      LEFT JOIN products pr ON pr.id = pi.product_id
      WHERE pi.purchase_id = ?
      ORDER BY pi.id
    ''', [purchaseId]);
  }

  Future<List<Map<String, Object?>>> getReturns() async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT pr.*, p.invoice_number, p.purchase_type, p.marketplace,
        CASE WHEN p.purchase_type = 'online' THEN COALESCE(NULLIF(p.marketplace, ''), 'Toko online')
          ELSE COALESCE(s.name, 'Pemasok') END AS supplier_name
      FROM purchase_returns pr
      JOIN purchases p ON p.id = pr.purchase_id
      LEFT JOIN suppliers s ON s.id = p.supplier_id
      ORDER BY pr.return_date DESC, pr.id DESC
    ''');
  }

  Future<List<Map<String, Object?>>> getAvailableReturnCredits() async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT pr.id AS return_id, pr.return_number, pr.total_amount,
        pr.credit_applied, pr.refund_received,
        (pr.total_amount - pr.credit_applied - pr.refund_received) AS available_credit,
        p.supplier_id, p.invoice_number AS source_invoice, s.name AS supplier_name
      FROM purchase_returns pr
      JOIN purchases p ON p.id = pr.purchase_id
      JOIN suppliers s ON s.id = p.supplier_id
      WHERE pr.status = 'active' AND pr.total_amount > pr.credit_applied + pr.refund_received
      ORDER BY pr.return_date ASC, pr.id ASC
    ''');
  }

  Future<List<Map<String, Object?>>> getCreditTargetInvoices(int returnId) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT p.id, p.invoice_number, p.purchase_date, p.total, p.paid,
        p.return_credit,
        MAX(p.total - p.paid - p.return_credit, 0) AS remaining_amount
      FROM purchases p
      WHERE p.supplier_id = (
        SELECT source.supplier_id
        FROM purchase_returns source_return
        JOIN purchases source ON source.id = source_return.purchase_id
        WHERE source_return.id = ?
      )
        AND p.status = 'active' AND p.total > p.paid + p.return_credit
      ORDER BY p.purchase_date ASC, p.id ASC
    ''', [returnId]);
  }

  Future<List<Map<String, Object?>>> getCreditApplications(int returnId) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');
    final db = await _db;
    return db.rawQuery('''
      SELECT a.*, p.invoice_number
      FROM supplier_return_credit_applications a
      JOIN purchases p ON p.id = a.purchase_id
      WHERE a.return_id = ?
      ORDER BY a.created_at DESC, a.id DESC
    ''', [returnId]);
  }

  Future<void> applyReturnCredit({
    required int returnId,
    required int purchaseId,
    required int amount,
  }) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');

    if (amount <= 0) throw ArgumentError('Jumlah kredit harus lebih dari nol.');
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT pr.id AS return_id, pr.return_number, pr.status, pr.total_amount,
          pr.credit_applied, pr.refund_received,
          source.supplier_id, source.status AS source_status,
          target.id AS target_id, target.invoice_number, target.supplier_id AS target_supplier_id,
          target.total, target.paid, target.return_credit, target.status AS target_status
        FROM purchase_returns pr
        JOIN purchases source ON source.id = pr.purchase_id
        JOIN purchases target ON target.id = ?
        WHERE pr.id = ?
        LIMIT 1
      ''', [purchaseId, returnId]);
      if (rows.isEmpty) throw StateError('Retur atau faktur tujuan tidak ditemukan.');
      final row = rows.first;
      if (row['status']?.toString() == 'cancelled' || row['source_status']?.toString() == 'cancelled' || row['target_status']?.toString() == 'cancelled') throw StateError('Retur atau faktur sudah dibatalkan.');
      final supplierId = (row['supplier_id'] as num?)?.toInt();
      final targetSupplierId = (row['target_supplier_id'] as num?)?.toInt();
      if (supplierId == null || supplierId != targetSupplierId) {
        throw StateError('Kredit hanya dapat digunakan pada faktur dari pemasok yang sama.');
      }
      final totalReturn = (row['total_amount'] as num?)?.toInt() ?? 0;
      final alreadyApplied = (row['credit_applied'] as num?)?.toInt() ?? 0;
      final refunded = (row['refund_received'] as num?)?.toInt() ?? 0;
      final availableCredit = totalReturn - alreadyApplied - refunded;
      if (amount > availableCredit) {
        throw StateError('Saldo kredit retur hanya tersisa Rp${availableCredit < 0 ? 0 : availableCredit}.');
      }
      final invoiceTotal = (row['total'] as num?)?.toInt() ?? 0;
      final paid = (row['paid'] as num?)?.toInt() ?? 0;
      final appliedToInvoice = (row['return_credit'] as num?)?.toInt() ?? 0;
      final remaining = invoiceTotal - paid - appliedToInvoice;
      if (amount > remaining) {
        throw StateError('Sisa utang faktur tujuan hanya Rp${remaining < 0 ? 0 : remaining}.');
      }
      final nextCredit = appliedToInvoice + amount;
      await txn.update('purchases', {
        'return_credit': nextCredit,
        'payment_status': paid + nextCredit >= invoiceTotal
            ? 'paid'
            : paid == 0 && nextCredit == 0 ? 'unpaid' : 'partial',
      }, where: 'id = ?', whereArgs: [purchaseId]);
      await txn.update('purchase_returns', {
        'credit_applied': alreadyApplied + amount,
      }, where: 'id = ?', whereArgs: [returnId]);
      await txn.insert('supplier_return_credit_applications', {
        'return_id': returnId,
        'purchase_id': purchaseId,
        'supplier_id': supplierId,
        'amount': amount,
        'created_at': DateTime.now().toIso8601String(),
      });
    });
  }

  Future<void> settleReturn({
    required int returnId,
    required int creditApplied,
    required int refundReceived,
    String refundPaymentMethod = 'cash',
  }) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');

    if (!['cash', 'bank_transfer'].contains(refundPaymentMethod)) {
      throw ArgumentError('Metode penerimaan refund tidak valid.');
    }
    if (creditApplied < 0 || refundReceived < 0) {
      throw ArgumentError('Nilai penyelesaian tidak boleh negatif.');
    }
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT pr.id, pr.return_number, pr.status, pr.purchase_id, pr.total_amount,
          pr.credit_applied, pr.refund_received,
          p.supplier_id, p.invoice_number, p.total, p.paid, p.return_credit, p.status AS purchase_status
        FROM purchase_returns pr
        JOIN purchases p ON p.id = pr.purchase_id
        WHERE pr.id = ?
        LIMIT 1
      ''', [returnId]);
      if (rows.isEmpty) throw StateError('Data retur tidak ditemukan.');
      final row = rows.first;
      if (row['status']?.toString() == 'cancelled' || row['purchase_status']?.toString() == 'cancelled') throw StateError('Retur atau faktur sudah dibatalkan.');
      final alreadyCredit = (row['credit_applied'] as num?)?.toInt() ?? 0;
      final alreadyRefund = (row['refund_received'] as num?)?.toInt() ?? 0;
      final total = (row['total_amount'] as num?)?.toInt() ?? 0;
      if (alreadyCredit + alreadyRefund + creditApplied + refundReceived > total) {
        throw StateError('Kredit dan uang kembali tidak boleh melebihi nilai retur Rp$total.');
      }
      final purchaseTotal = (row['total'] as num?)?.toInt() ?? 0;
      final paid = (row['paid'] as num?)?.toInt() ?? 0;
      final priorCredit = (row['return_credit'] as num?)?.toInt() ?? 0;
      final outstanding = purchaseTotal - paid - priorCredit;
      if (creditApplied > (outstanding < 0 ? 0 : outstanding)) {
        throw StateError('Kredit retur melebihi sisa utang faktur Rp${outstanding < 0 ? 0 : outstanding}.');
      }
      // Uang tunai dari pemasok hanya boleh diakui sebesar pembayaran
      // pembelian yang benar-benar pernah diterima pemasok, setelah refund
      // retur sebelumnya. Retur atas faktur yang belum dibayar hanya dapat
      // menjadi kredit untuk mengurangi utang, bukan pemasukan kas.
      final priorRefundRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(refund_received), 0) AS total
        FROM purchase_returns
        WHERE purchase_id = ? AND id != ?
      ''', [row['purchase_id'], returnId]);
      final priorRefunds = (priorRefundRows.first['total'] as num?)?.toInt() ?? 0;
      final availableCashRefund = (paid - priorRefunds - alreadyRefund)
          .clamp(0, 1 << 62).toInt();
      if (refundReceived > availableCashRefund) {
        throw StateError(
          'Pengembalian tunai pemasok melebihi pembayaran pembelian yang tersedia. '
          'Maksimal Rp$availableCashRefund; sisanya gunakan kredit untuk mengurangi utang.',
        );
      }
      final now = DateTime.now().toIso8601String();
      await txn.update('purchase_returns', {
        'credit_applied': alreadyCredit + creditApplied,
        'refund_received': alreadyRefund + refundReceived,
      }, where: 'id = ?', whereArgs: [returnId]);
      if (creditApplied > 0) {
        final supplierId = (row['supplier_id'] as num?)?.toInt();
        if (supplierId == null) {
          throw StateError('Faktur retur tidak memiliki data pemasok untuk mencatat kredit.');
        }
        final nextCredit = priorCredit + creditApplied;
        final nextOutstanding = purchaseTotal - paid - nextCredit;
        await txn.update('purchases', {
          'return_credit': nextCredit,
          'payment_status': nextOutstanding <= 0 ? 'paid' : paid == 0 ? 'unpaid' : 'partial',
        }, where: 'id = ?', whereArgs: [row['purchase_id']]);
        await txn.insert('supplier_return_credit_applications', {
          'return_id': returnId,
          'purchase_id': row['purchase_id'],
          'supplier_id': supplierId,
          'amount': creditApplied,
          'created_at': now,
        });
      }
      if (refundReceived > 0) {
        await txn.insert('cash_transactions', {
          'transaction_type': 'income',
          'category': 'Pengembalian retur pembelian',
          'description': 'Pengembalian uang retur ${row['return_number']} dari faktur ${row['invoice_number']}',
          'amount': refundReceived,
          'reference_type': 'purchase_return_refund',
          'reference_id': returnId,
          'payment_method': refundPaymentMethod,
          'transaction_date': now,
        });
      }
    });
  }

  /// Membagi diskon tingkat faktur ke setiap baris secara proporsional.
  /// Sisa terbesar memastikan seluruh diskon teralokasi tanpa selisih rupiah.
  List<int> _allocateInvoiceDiscount(List<int> lineSubtotals, int discount) {
    final subtotal = lineSubtotals.fold<int>(0, (sum, value) => sum + value);
    if (discount <= 0 || subtotal <= 0) {
      return List<int>.filled(lineSubtotals.length, 0);
    }
    final allocations = <int>[];
    final remainders = <int>[];
    var allocated = 0;
    for (final value in lineSubtotals) {
      final numerator = discount * value;
      final base = numerator ~/ subtotal;
      allocations.add(base);
      remainders.add(numerator % subtotal);
      allocated += base;
    }
    final order = List<int>.generate(lineSubtotals.length, (index) => index)
      ..sort((a, b) => remainders[b].compareTo(remainders[a]));
    for (var index = 0; index < discount - allocated; index++) {
      allocations[order[index % order.length]]++;
    }
    return allocations;
  }

  Future<int> createReturn({
    required int purchaseId,
    required String returnNumber,
    required Map<int, int> quantities,
    Map<int, Map<String, int>> packageBreakdowns = const {},
    String? notes,
  }) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');

    if (quantities.isEmpty || quantities.values.every((q) => q <= 0)) {
      throw ArgumentError('Pilih minimal satu barang dan jumlah retur.');
    }
    final number = returnNumber.trim();
    if (number.isEmpty) throw ArgumentError('Nomor retur wajib diisi.');

    final db = await _db;
    return db.transaction((txn) async {
      final purchase = await txn.query('purchases',
        columns: ['id', 'invoice_number', 'status', 'discount'], where: 'id = ?', whereArgs: [purchaseId], limit: 1);
      if (purchase.isEmpty) throw StateError('Faktur pembelian tidak ditemukan.');
      if (purchase.first['status']?.toString() == 'cancelled') throw StateError('Faktur pembelian sudah dibatalkan.');
      final allItems = await txn.query(
        'purchase_items',
        where: 'purchase_id = ?',
        whereArgs: [purchaseId],
        orderBy: 'id ASC',
      );
      final lineSubtotals = allItems.map((item) =>
        (item['subtotal'] as num?)?.toInt() ??
        ((item['quantity'] as num?)?.toInt() ?? 0) * ((item['unit_cost'] as num?)?.toInt() ?? 0) -
        ((item['discount'] as num?)?.toInt() ?? 0),
      ).toList();
      final invoiceDiscount = (purchase.first['discount'] as num?)?.toInt() ?? 0;
      final allocatedInvoiceDiscounts = _allocateInvoiceDiscount(lineSubtotals, invoiceDiscount);
      final invoiceDiscountByItemId = <int, int>{
        for (var index = 0; index < allItems.length; index++)
          (allItems[index]['id'] as num).toInt(): allocatedInvoiceDiscounts[index],
      };

      var total = 0;
      final selected = <Map<String, Object?>>[];
      for (final entry in quantities.entries) {
        final quantity = entry.value;
        if (quantity <= 0) continue;
        final itemRows = await txn.query('purchase_items',
          where: 'id = ? AND purchase_id = ?', whereArgs: [entry.key, purchaseId], limit: 1);
        if (itemRows.isEmpty) throw StateError('Barang tidak sesuai dengan faktur pembelian.');
        final item = itemRows.first;
        final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
        final returnedRows = await txn.rawQuery('''
          SELECT COALESCE(SUM(pri.quantity), 0) AS total
          FROM purchase_return_items pri
          JOIN purchase_returns pr ON pr.id = pri.purchase_return_id
          WHERE pri.purchase_item_id = ? AND pr.status = 'active'
        ''', [entry.key]);
        final alreadyReturned = (returnedRows.first['total'] as num?)?.toInt() ?? 0;
        final available = received - alreadyReturned;
        if (quantity > available) {
          throw StateError('Retur ${item['product_name']} melebihi jumlah yang sudah diterima dan belum diretur ($available).');
        }
        final orderedQuantity = (item['quantity'] as num?)?.toInt() ?? 0;
        if (orderedQuantity <= 0) {
          throw StateError('Jumlah pesanan ${item['product_name']} tidak valid untuk menghitung nilai retur.');
        }
        final unitCost = (item['unit_cost'] as num?)?.toInt() ?? 0;
        final grossLineSubtotal = (item['subtotal'] as num?)?.toInt() ??
            orderedQuantity * unitCost - ((item['discount'] as num?)?.toInt() ?? 0);
        final lineSubtotal = grossLineSubtotal - (invoiceDiscountByItemId[entry.key] ?? 0);
        // Diskon faktur dialokasikan proporsional ke semua baris dengan metode
        // sisa terbesar, sama seperti pembentukan HPP pembelian. Nilai retur
        // lalu dihitung kumulatif agar retur parsial tidak melebihi nilai bersih.
        final previousReturnedValue =
            (lineSubtotal * alreadyReturned + orderedQuantity ~/ 2) ~/ orderedQuantity;
        final nextReturnedValue =
            (lineSubtotal * (alreadyReturned + quantity) + orderedQuantity ~/ 2) ~/ orderedQuantity;
        final returnSubtotal = nextReturnedValue - previousReturnedValue;
        final productId = item['product_id'] as int?;
        var sealedPackages = 0;
        var looseQuantity = 0;
        if (productId != null && item['variant_id'] == null) {
          final productRows = await txn.query('products', columns: ['package_tracking_enabled', 'package_size'], where: 'id = ?', whereArgs: [productId], limit: 1);
          final tracked = productRows.isNotEmpty && (productRows.first['package_tracking_enabled'] as num?)?.toInt() == 1;
          if (tracked) {
            final breakdown = packageBreakdowns[entry.key];
            if (breakdown == null) throw StateError('Pilih jumlah kemasan utuh dan barang lepas untuk ${item['product_name']}.');
            sealedPackages = breakdown['sealedPackages'] ?? 0;
            looseQuantity = breakdown['looseQuantity'] ?? 0;
            final packageSize = (productRows.first['package_size'] as num?)?.toInt() ?? 0;
            if (sealedPackages < 0 || looseQuantity < 0 || sealedPackages * packageSize + looseQuantity != quantity) {
              throw StateError('Rincian retur ${item['product_name']} harus sama dengan jumlah retur ($quantity).');
            }
            if (packageSize <= 0) throw StateError('Ukuran kemasan ${item['product_name']} tidak valid.');
          }
        }
        total += returnSubtotal;
        selected.add({
          'purchase_item_id': entry.key,
          'product_id': productId,
          'variant_id': item['variant_id'],
          'product_name': item['product_name'],
          'quantity': quantity,
          'unit_cost': unitCost,
          'subtotal': returnSubtotal,
          'sealed_packages': sealedPackages,
          'loose_quantity': looseQuantity,
        });
      }
      if (selected.isEmpty) throw ArgumentError('Jumlah retur harus lebih dari nol.');

      final returnId = await txn.insert('purchase_returns', {
        'purchase_id': purchaseId,
        'return_number': number,
        'total_amount': total,
        'notes': _nullable(notes),
        'return_date': DateTime.now().toIso8601String(),
      });

      for (final item in selected) {
        final returnItemId = await txn.insert('purchase_return_items', {
          'purchase_item_id': item['purchase_item_id'],
          'product_id': item['product_id'],
          'variant_id': item['variant_id'],
          'product_name': item['product_name'],
          'quantity': item['quantity'],
          'unit_cost': item['unit_cost'],
          'subtotal': item['subtotal'],
          'purchase_return_id': returnId,
          // Isi eksplisit agar database hasil migrasi lama tidak meninggalkan
          // NULL yang dikhususkan untuk retur historis sebelum versi 34.
          'stock_deducted': 0,
        });
        final productId = item['product_id'] as int?;
        if (productId == null) continue;
        final variantId = (item['variant_id'] as num?)?.toInt();
        final ownerTable = variantId == null ? 'products' : 'product_variants';
        final owners = await txn.query(ownerTable,
          columns: variantId == null
              ? ['stock', 'track_stock', 'purchase_price', 'package_tracking_enabled']
              : ['stock', 'track_stock', 'purchase_price'],
          where: 'id = ?', whereArgs: [variantId ?? productId], limit: 1);
        if (owners.isEmpty) throw StateError('Produk/varian retur tidak ditemukan.');
        if ((owners.first['track_stock'] as num?)?.toInt() != 1) continue;
        final isPackageTracked = variantId == null &&
            (owners.first['package_tracking_enabled'] as num?)?.toInt() == 1;
        await txn.update(
          'purchase_return_items',
          {'stock_deducted': 1},
          where: 'id = ?',
          whereArgs: [returnItemId],
        );
        final before = (owners.first['stock'] as num?)?.toInt() ?? 0;
        final quantity = item['quantity'] as int;
        if (before < quantity) {
          throw StateError('Stok ${item['product_name']} tidak cukup untuk retur. Stok tersedia: $before.');
        }

        final after = before - quantity;
        if (isPackageTracked) {
          final sealedCount = (item['sealed_packages'] as num?)?.toInt() ?? 0;
          var looseRemaining = (item['loose_quantity'] as num?)?.toInt() ?? 0;
          final packageRows = await txn.query('products', columns: ['package_size'], where: 'id = ?', whereArgs: [productId], limit: 1);
          final packageSize = (packageRows.first['package_size'] as num?)?.toInt() ?? 0;
          final now = DateTime.now().toIso8601String();
          for (var index = 0; index < sealedCount; index++) {
            final containers = await txn.query('product_package_containers',
              where: "product_id = ? AND source_purchase_id = ? AND source_purchase_item_id = ? AND status = 'sealed' AND quantity_remaining = ?",
              whereArgs: [productId, purchaseId, item['purchase_item_id'], packageSize],
              orderBy: 'created_at ASC, id ASC', limit: 1);
            if (containers.isEmpty) throw StateError('Kemasan utuh asal faktur tidak cukup untuk retur ${item['product_name']}.');
            final container = containers.first;
            final containerId = (container['id'] as num).toInt();
            await txn.update('product_package_containers', {'quantity_remaining': 0, 'status': 'empty'}, where: 'id = ?', whereArgs: [containerId]);
            await txn.insert('purchase_return_package_allocations', {
              'return_id': returnId, 'return_item_id': returnItemId, 'container_id': containerId,
              'quantity': packageSize, 'previous_quantity_remaining': packageSize, 'previous_status': 'sealed',
              'expected_quantity_remaining': 0, 'expected_status': 'empty', 'created_at': now,
            });
            await txn.insert('product_package_events', {
              'product_id': productId, 'container_id': containerId, 'event_type': 'purchase_return_sealed',
              'quantity': packageSize, 'stock_before': before, 'stock_after': after,
              'reference_type': 'purchase_return', 'reference_id': returnId,
              'notes': 'Retur satu kemasan utuh dari faktur ${purchase.first['invoice_number']}.', 'created_at': now,
            });
          }
          while (looseRemaining > 0) {
            final containers = await txn.query('product_package_containers',
              where: "product_id = ? AND source_purchase_id = ? AND source_purchase_item_id = ? AND status = 'open' AND quantity_remaining > 0",
              whereArgs: [productId, purchaseId, item['purchase_item_id']],
              orderBy: 'created_at ASC, id ASC', limit: 1);
            if (containers.isEmpty) throw StateError('Isi kemasan terbuka dari faktur asal tidak cukup untuk retur ${item['product_name']}.');
            final container = containers.first;
            final containerId = (container['id'] as num).toInt();
            final previousQuantity = (container['quantity_remaining'] as num).toInt();
            final take = previousQuantity < looseRemaining ? previousQuantity : looseRemaining;
            final nextQuantity = previousQuantity - take;
            final nextStatus = nextQuantity == 0 ? 'empty' : 'open';
            await txn.update('product_package_containers', {'quantity_remaining': nextQuantity, 'status': nextStatus}, where: 'id = ?', whereArgs: [containerId]);
            await txn.insert('purchase_return_package_allocations', {
              'return_id': returnId, 'return_item_id': returnItemId, 'container_id': containerId,
              'quantity': take, 'previous_quantity_remaining': previousQuantity, 'previous_status': 'open',
              'expected_quantity_remaining': nextQuantity, 'expected_status': nextStatus, 'created_at': now,
            });
            await txn.insert('product_package_events', {
              'product_id': productId, 'container_id': containerId, 'event_type': 'purchase_return_loose',
              'quantity': take, 'stock_before': before, 'stock_after': after,
              'reference_type': 'purchase_return', 'reference_id': returnId,
              'notes': 'Retur barang lepas dari kemasan terbuka faktur ${purchase.first['invoice_number']}.', 'created_at': now,
            });
            looseRemaining -= take;
          }
        }
        var batchRemaining = quantity;
        final variantFilter = variantId == null ? 'variant_id IS NULL' : 'variant_id = ?';
        final ownerArgs = variantId == null ? <Object?>[productId] : <Object?>[productId, variantId];
        final sourceBatches = await txn.query(
          'inventory_cost_batches',
          where: 'product_id = ? AND $variantFilter AND purchase_item_id = ? AND quantity_remaining > 0',
          whereArgs: [...ownerArgs, item['purchase_item_id']],
          orderBy: 'received_at ASC, id ASC',
        );
        final batches = variantId != null || isPackageTracked || sourceBatches.isNotEmpty
            ? sourceBatches
            : await txn.query(
                'inventory_cost_batches',
                where: 'product_id = ? AND variant_id IS NULL AND quantity_remaining > 0',
                whereArgs: [productId],
                orderBy: 'received_at ASC, id ASC',
              );
        for (final batch in batches) {
          if (batchRemaining <= 0) break;
          final availableBatch = batch['quantity_remaining'] as int? ?? 0;
          final take = availableBatch < batchRemaining ? availableBatch : batchRemaining;
          if (take <= 0) continue;
          await txn.update('inventory_cost_batches', {
            'quantity_remaining': availableBatch - take,
          }, where: 'id = ?', whereArgs: [batch['id']]);
          await txn.insert('purchase_return_batch_allocations', {
            'return_id': returnId,
            'return_item_id': returnItemId,
            'batch_id': batch['id'],
            'quantity': take,
            'unit_cost': batch['unit_cost'] ?? 0,
            'created_at': DateTime.now().toIso8601String(),
          });
          batchRemaining -= take;
        }
        if (batchRemaining > 0) {
          throw StateError('Stok batch asal tidak mencukupi untuk retur. Sisa yang dapat diretur dari batch ini belum cukup.');
        }
        final settingRows = await txn.query(
          'app_settings',
          columns: ['setting_value'],
          where: 'setting_key = ?',
          whereArgs: ['purchase_cost_method'],
          limit: 1,
        );
        final costMethod = settingRows.isEmpty
            ? 'weighted_average'
            : settingRows.first['setting_value']?.toString();
        if (costMethod == 'weighted_average') {
          final totals = await txn.rawQuery('''
            SELECT COALESCE(SUM(quantity_remaining), 0) AS quantity,
              COALESCE(SUM(quantity_remaining * unit_cost), 0) AS value
            FROM inventory_cost_batches
            WHERE product_id = ? AND $variantFilter AND quantity_remaining > 0
          ''', ownerArgs);
          final remainingQty = (totals.first['quantity'] as num?)?.toInt() ?? 0;
          final remainingValue = (totals.first['value'] as num?)?.toInt() ?? 0;
          if (remainingQty > 0) {
            await txn.update(ownerTable, {
              'purchase_price': (remainingValue / remainingQty).round(),
            }, where: 'id = ?', whereArgs: [variantId ?? productId]);
          }
        }
        await txn.update(ownerTable, {
          'stock': after,
          'updated_at': DateTime.now().toIso8601String(),
        }, where: 'id = ?', whereArgs: [variantId ?? productId]);
        await txn.insert('stock_movements', {
          'product_id': productId,
          'variant_id': variantId,
          'movement_type': 'out',
          'quantity': quantity,
          'stock_before': before,
          'stock_after': after,
          'reference_type': 'purchase_return',
          'reference_id': returnId,
          'notes': 'Retur ${number} dari faktur ${purchase.first['invoice_number']}',
        });
      }
      return returnId;
    });
  }

  Future<void> cancelReturn({
    required int returnId,
    required String reason,
  }) async {
    AuthSession.instance.requireAdmin('Fitur ini hanya dapat diakses Admin.');

    final note = reason.trim();
    if (note.isEmpty) throw ArgumentError('Alasan pembatalan wajib diisi.');
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT pr.*, p.invoice_number
        FROM purchase_returns pr
        JOIN purchases p ON p.id = pr.purchase_id
        WHERE pr.id = ?
        LIMIT 1
      ''', [returnId]);
      if (rows.isEmpty) throw StateError('Retur pembelian tidak ditemukan.');
      final row = rows.first;
      if (row['status']?.toString() == 'cancelled') {
        throw StateError('Retur ini sudah dibatalkan sebelumnya.');
      }
      final credit = (row['credit_applied'] as num?)?.toInt() ?? 0;
      final refund = (row['refund_received'] as num?)?.toInt() ?? 0;
      if (credit > 0 || refund > 0) {
        throw StateError(
          'Retur sudah diselesaikan dengan kredit atau uang kembali. Batalkan/selesaikan pembalikan tersebut terlebih dahulu.',
        );
      }
      final applications = await txn.query(
        'supplier_return_credit_applications',
        columns: ['id'],
        where: 'return_id = ?',
        whereArgs: [returnId],
        limit: 1,
      );
      if (applications.isNotEmpty) {
        throw StateError('Riwayat pemakaian kredit retur ditemukan. Retur tidak dapat dibatalkan otomatis.');
      }
      final allocations = await txn.query(
        'purchase_return_batch_allocations',
        where: 'return_id = ?',
        whereArgs: [returnId],
        orderBy: 'id ASC',
      );
      final packageAllocations = await txn.query(
        'purchase_return_package_allocations',
        where: 'return_id = ?',
        whereArgs: [returnId],
        orderBy: 'id ASC',
      );
      final returnItems = await txn.query(
        'purchase_return_items',
        where: 'purchase_return_id = ?',
        whereArgs: [returnId],
      );
      final returnItemById = <int, Map<String, Object?>>{};
      for (final item in returnItems) {
        final itemId = (item['id'] as num?)?.toInt();
        if (itemId != null) returnItemById[itemId] = item;
      }
      final allocationByItem = <int, int>{};
      final packageAllocationByItem = <int, int>{};
      for (final allocation in packageAllocations) {
        final itemId = (allocation['return_item_id'] as num?)?.toInt();
        final quantity = (allocation['quantity'] as num?)?.toInt() ?? 0;
        final containerId = (allocation['container_id'] as num?)?.toInt();
        if (itemId == null || containerId == null || quantity <= 0 || !returnItemById.containsKey(itemId)) {
          throw StateError('Alokasi wadah retur tidak valid. Pembatalan dihentikan.');
        }
        packageAllocationByItem[itemId] = (packageAllocationByItem[itemId] ?? 0) + quantity;
      }
      for (final allocation in allocations) {
        final itemId = (allocation['return_item_id'] as num?)?.toInt();
        final batchId = (allocation['batch_id'] as num?)?.toInt();
        final quantity = (allocation['quantity'] as num?)?.toInt() ?? 0;
        final returnItem = itemId == null ? null : returnItemById[itemId];
        if (returnItem == null || batchId == null || quantity <= 0) {
          throw StateError(
            'Alokasi batch retur tidak valid. Pembatalan dihentikan untuk menjaga nilai persediaan.',
          );
        }
        final productId = (returnItem['product_id'] as num?)?.toInt();
        final batches = await txn.query(
          'inventory_cost_batches',
          columns: ['product_id', 'variant_id', 'purchase_item_id'],
          where: 'id = ?',
          whereArgs: [batchId],
          limit: 1,
        );
        final variantId = (returnItem['variant_id'] as num?)?.toInt();
        if (productId == null || batches.isEmpty ||
            (batches.first['product_id'] as num?)?.toInt() != productId ||
            (batches.first['variant_id'] as num?)?.toInt() != variantId ||
            (batches.first['purchase_item_id'] as num?)?.toInt() !=
                (returnItem['purchase_item_id'] as num?)?.toInt()) {
          throw StateError(
            'Batch alokasi tidak sesuai dengan produk retur. Pembatalan dihentikan.',
          );
        }
        allocationByItem[itemId!] = (allocationByItem[itemId] ?? 0) + quantity;
      }

      // Gunakan pergerakan stok saat retur dibuat sebagai sumber kebenaran.
      // track_stock dapat berubah setelah transaksi dan tidak boleh mengubah
      // keputusan apakah stok perlu dikembalikan.
      final stockMovements = await txn.query(
        'stock_movements',
        columns: ['product_id', 'variant_id', 'movement_type', 'quantity'],
        where: 'reference_type = ? AND reference_id = ?',
        whereArgs: ['purchase_return', returnId],
      );
      final recordedOutByOwner = <String, int>{};
      for (final movement in stockMovements) {
        if (movement['movement_type']?.toString() != 'out') {
          throw StateError('Riwayat pergerakan stok retur tidak valid. Pembatalan dihentikan.');
        }
        final productId = (movement['product_id'] as num?)?.toInt();
        final variantId = (movement['variant_id'] as num?)?.toInt();
        final quantity = (movement['quantity'] as num?)?.toInt() ?? 0;
        if (productId == null || quantity <= 0) throw StateError('Detail pergerakan stok retur tidak valid. Pembatalan dihentikan.');
        final key = '$productId:${variantId ?? 'product'}';
        recordedOutByOwner[key] = (recordedOutByOwner[key] ?? 0) + quantity;
      }
      final expectedByOwner = <String, Map<String, Object?>>{};
      for (final item in returnItems) {
        final productId = (item['product_id'] as num?)?.toInt();
        final variantId = (item['variant_id'] as num?)?.toInt();
        final quantity = (item['quantity'] as num?)?.toInt() ?? 0;
        final stockDeducted = (item['stock_deducted'] as num?)?.toInt();
        if (productId != null && quantity > 0 && stockDeducted != 0) {
          final key = '$productId:${variantId ?? 'product'}';
          final owner = expectedByOwner.putIfAbsent(key, () => {'product_id': productId, 'variant_id': variantId, 'quantity': 0});
          owner['quantity'] = (owner['quantity'] as int) + quantity;
        }
      }
      for (final key in recordedOutByOwner.keys) {
        if (!expectedByOwner.containsKey(key)) {
          throw StateError(
            'Riwayat stok retur memuat produk yang tidak ada pada detail retur. Pembatalan dihentikan.',
          );
        }
      }

      final restoreByOwner = <String, Map<String, Object?>>{};
      for (final entry in expectedByOwner.entries) {
        final key = entry.key;
        final owner = entry.value;
        final expectedQuantity = owner['quantity'] as int;
        final recordedQuantity = recordedOutByOwner[key];
        if (recordedQuantity != null) {
          if (recordedQuantity != expectedQuantity) {
            throw StateError(
              'Riwayat stok retur tidak sesuai dengan detail barang. Pembatalan dihentikan untuk menjaga stok.',
            );
          }
          restoreByOwner[key] = {...owner, 'quantity': recordedQuantity};
          continue;
        }

        // Retur lama tanpa movement tidak menyimpan bukti apakah stok
        // dikurangi saat retur dibuat. Jangan menebak dari pengaturan saat ini.
        throw StateError(
          'Retur lama tidak memiliki riwayat pergerakan stok. Pembatalan otomatis dihentikan untuk audit stok.',
        );
      }

      for (final item in returnItems) {
        final itemId = (item['id'] as num?)?.toInt();
        final expected = (item['quantity'] as num?)?.toInt() ?? 0;
        final productId = (item['product_id'] as num?)?.toInt();
        final stockDeducted = (item['stock_deducted'] as num?)?.toInt();
        final stockWasDeducted = productId != null &&
            (stockDeducted == 1 ||
                (stockDeducted == null &&
                    restoreByOwner.containsKey('$productId:${(item['variant_id'] as num?)?.toInt() ?? 'product'}')));
        final allocatedQuantity =
            itemId == null ? 0 : (allocationByItem[itemId] ?? 0);
        final packageAllocatedQuantity = itemId == null ? 0 : (packageAllocationByItem[itemId] ?? 0);
        final productRows = productId == null || item['variant_id'] != null ? <Map<String, Object?>>[] : await txn.query(
          'products', columns: ['package_tracking_enabled'], where: 'id = ?', whereArgs: [productId], limit: 1);
        final packageTracked = productRows.isNotEmpty && (productRows.first['package_tracking_enabled'] as num?)?.toInt() == 1;
        if (packageTracked && packageAllocatedQuantity != expected) {
          throw StateError('Alokasi wadah retur tidak lengkap. Pembatalan dihentikan untuk menjaga stok fisik.');
        }
        if (!packageTracked && packageAllocatedQuantity > 0) {
          throw StateError('Alokasi wadah ditemukan untuk produk tanpa pelacakan kemasan. Pembatalan dihentikan.');
        }
        if (stockWasDeducted && allocatedQuantity != expected) {
          throw StateError(
            'Alokasi batch retur tidak lengkap. Pembatalan otomatis dihentikan untuk menjaga stok.',
          );
        }
        if (!stockWasDeducted && allocatedQuantity > 0) {
          throw StateError(
            'Alokasi batch ditemukan untuk barang yang tidak mengurangi stok. Pembatalan dihentikan untuk audit persediaan.',
          );
        }
      }
      if (allocations.isEmpty && restoreByOwner.isNotEmpty) {
        throw StateError(
          'Retur ini dibuat sebelum pencatatan alokasi batch tersedia. Pembatalan otomatis tidak aman; stok perlu diaudit terlebih dahulu.',
        );
      }
      for (final allocation in packageAllocations) {
        final containerId = (allocation['container_id'] as num).toInt();
        final expectedQuantity = (allocation['expected_quantity_remaining'] as num).toInt();
        final expectedStatus = allocation['expected_status']?.toString();
        final containers = await txn.query('product_package_containers', where: 'id = ?', whereArgs: [containerId], limit: 1);
        if (containers.isEmpty || (containers.first['quantity_remaining'] as num?)?.toInt() != expectedQuantity || containers.first['status']?.toString() != expectedStatus) {
          throw StateError('Wadah retur sudah berubah setelah retur dibuat. Pembatalan ditolak agar tidak mengembalikan stok dua kali.');
        }
        final returnEvents = await txn.query('product_package_events',
          columns: ['id'],
          where: "container_id = ? AND reference_type = 'purchase_return' AND reference_id = ?",
          whereArgs: [containerId, returnId],
          orderBy: 'id DESC',
          limit: 1);
        if (returnEvents.isEmpty) {
          throw StateError('Riwayat event retur wadah tidak ditemukan. Pembatalan dihentikan.');
        }
        final laterEvents = await txn.query('product_package_events',
          columns: ['id'],
          where: 'container_id = ? AND id > ?',
          whereArgs: [containerId, returnEvents.first['id']],
          limit: 1);
        if (laterEvents.isNotEmpty) {
          throw StateError('Wadah sudah memiliki aktivitas setelah retur. Batalkan aktivitas berikutnya terlebih dahulu sebelum membatalkan retur ini.');
        }
      }
      for (final allocation in packageAllocations) {
        final containerId = (allocation['container_id'] as num).toInt();
        final previousQuantity = (allocation['previous_quantity_remaining'] as num).toInt();
        final previousStatus = allocation['previous_status']?.toString();
        final container = (await txn.query('product_package_containers', where: 'id = ?', whereArgs: [containerId], limit: 1)).first;
        final productId = (container['product_id'] as num).toInt();
        final before = (container['quantity_remaining'] as num).toInt();
        await txn.update('product_package_containers', {'quantity_remaining': previousQuantity, 'status': previousStatus}, where: 'id = ?', whereArgs: [containerId]);
        await txn.insert('product_package_events', {
          'product_id': productId, 'container_id': containerId,
          'event_type': 'purchase_return_cancelled',
          'quantity': (allocation['quantity'] as num).toInt(),
          'stock_before': before, 'stock_after': previousQuantity,
          'reference_type': 'purchase_return_cancel', 'reference_id': returnId,
          'notes': 'Pemulihan wadah karena pembatalan retur: $note',
          'created_at': DateTime.now().toIso8601String(),
        });
      }
      for (final entry in restoreByOwner.entries) {
        final productId = entry.value['product_id'] as int;
        final variantId = entry.value['variant_id'] as int?;
        final quantity = entry.value['quantity'] as int;
        final table = variantId == null ? 'products' : 'product_variants';
        final owners = await txn.query(table, columns: ['stock'], where: 'id = ?', whereArgs: [variantId ?? productId], limit: 1);
        if (owners.isEmpty) throw StateError('Produk/varian retur tidak ditemukan.');
        final before = (owners.first['stock'] as num?)?.toInt() ?? 0;
        final after = before + quantity;
        await txn.update(table, {'stock': after, 'updated_at': DateTime.now().toIso8601String()},
          where: 'id = ?', whereArgs: [variantId ?? productId]);
        await txn.insert('stock_movements', {
          'product_id': productId, 'variant_id': variantId, 'movement_type': 'in',
          'quantity': quantity, 'stock_before': before, 'stock_after': after,
          'reference_type': 'purchase_return_cancel', 'reference_id': returnId,
          'notes': 'Pembatalan retur ${row['return_number']}: $note',
        });
      }
      for (final allocation in allocations) {
        final batchId = (allocation['batch_id'] as num).toInt();
        final quantity = (allocation['quantity'] as num).toInt();
        final updated = await txn.rawUpdate(
          'UPDATE inventory_cost_batches SET quantity_remaining = quantity_remaining + ? WHERE id = ?',
          [quantity, batchId],
        );
        if (updated != 1) throw StateError('Batch asal retur tidak ditemukan; transaksi dibatalkan.');
      }
      final settingRows = await txn.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: ['purchase_cost_method'],
        limit: 1,
      );
      final method = settingRows.isEmpty
          ? 'weighted_average'
          : settingRows.first['setting_value']?.toString();
      if (method == 'weighted_average') {
        for (final owner in restoreByOwner.values) {
          final productId = owner['product_id'] as int;
          final variantId = owner['variant_id'] as int?;
          final table = variantId == null ? 'products' : 'product_variants';
          final filter = variantId == null ? 'variant_id IS NULL' : 'variant_id = ?';
          final args = variantId == null ? <Object?>[productId] : <Object?>[productId, variantId];
          final totals = await txn.rawQuery('''
            SELECT COALESCE(SUM(quantity_remaining), 0) AS quantity,
              COALESCE(SUM(quantity_remaining * unit_cost), 0) AS value
            FROM inventory_cost_batches
            WHERE product_id = ? AND $filter AND quantity_remaining > 0
          ''', args);
          final quantity = (totals.first['quantity'] as num?)?.toInt() ?? 0;
          final value = (totals.first['value'] as num?)?.toInt() ?? 0;
          if (quantity > 0) await txn.update(table, {'purchase_price': (value / quantity).round()},
            where: 'id = ?', whereArgs: [variantId ?? productId]);
        }
      }
      await txn.update('purchase_returns', {
        'status': 'cancelled',
        'cancelled_at': DateTime.now().toIso8601String(),
        'cancel_reason': note,
      }, where: 'id = ?', whereArgs: [returnId]);
    });
  }

  String? _nullable(String? value) {
    final text = value?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}
