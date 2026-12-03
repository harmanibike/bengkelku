import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/products/data/product_package_stock_repository.dart';
import 'package:bengkelku_pos/features/purchases/data/purchase_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory =
        await Directory.systemTemp.createTemp('bengkelku_ecer_partial_');
    await databaseFactory.setDatabasesPath(testDirectory.path);
    pathProviderChannel.setMockMethodCallHandler((call) async => testDirectory.path);
    AuthSession.instance.signIn({
      'id': 1,
      'role': 'admin',
      'display_name': 'Admin Pengujian',
    });
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    AuthSession.instance.signOut();
    pathProviderChannel.setMockMethodCallHandler(null);
    if (await testDirectory.exists()) {
      await testDirectory.delete(recursive: true);
    }
  });

  test('partial ecer receipts accumulate exact stock, package ledger, and HPP',
      () async {
    final db = await AppDatabase.instance.database;
    final productId = await db.insert('products', {
      'name': 'Mur Baut Partial Ecer',
      'selling_price': 250,
      'purchase_price': 0,
      'stock': 0,
      'track_stock': 1,
      'is_active': 1,
    });
    await ProductPackageStockRepository().activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 0,
      openedPackageQuantity: 0,
      confirmPhysicalCount: true,
    );

    final purchases = PurchaseRepository();
    final purchaseId = await purchases.createPurchase(
      invoiceNumber: 'INT-ECER-PARTIAL-001',
      purchaseType: 'online',
      marketplace: 'Toko Uji',
      items: [
        {
          'product_id': productId,
          'product_name': 'Mur Baut Partial Ecer',
          'quantity': 10,
          'unit_cost': 120,
        },
      ],
    );
    final item = (await db.query(
      'purchase_items',
      where: 'purchase_id = ?',
      whereArgs: [purchaseId],
      limit: 1,
    )).single;
    final itemId = item['id'] as int;

    await purchases.receivePurchaseItems(
      purchaseId: purchaseId,
      receivedQuantities: {itemId: 4},
      packageBreakdowns: {
        itemId: {'sealedPackages': 0, 'looseQuantity': 4},
      },
    );
    var product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['stock'], 4);

    await purchases.receivePurchaseItems(
      purchaseId: purchaseId,
      receivedQuantities: {itemId: 6},
      packageBreakdowns: {
        itemId: {'sealedPackages': 0, 'looseQuantity': 6},
      },
    );

    product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['stock'], 10);

    final receivedItem = (await db.query(
      'purchase_items',
      where: 'id = ?',
      whereArgs: [itemId],
      limit: 1,
    )).single;
    expect(receivedItem['quantity_received'], 10);
    expect(receivedItem['received_cost_total'], 1200);

    final batches = await db.query(
      'inventory_cost_batches',
      where: 'purchase_item_id = ? AND quantity_remaining > 0',
      whereArgs: [itemId],
    );
    expect(
      batches.fold<int>(
        0,
        (sum, row) => sum + (row['quantity_remaining'] as int),
      ),
      10,
    );
    expect(
      batches.fold<int>(
        0,
        (sum, row) =>
            sum +
            (row['quantity_remaining'] as int) * (row['unit_cost'] as int),
      ),
      1200,
    );

    final summary =
        await ProductPackageStockRepository().getSummary(productId);
    expect(summary['sealed_package_count'], 0);
    expect(summary['opened_package_quantity'], 10);
    expect(summary['physical_quantity'], 10);
    expect(summary['is_reconciled'], isTrue);
  });
}
