import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/products/data/product_package_stock_repository.dart';
import 'package:bengkelku_pos/features/purchases/data/purchase_quantity_converter.dart';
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
        await Directory.systemTemp.createTemp('bengkelku_ecer_purchase_');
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

  test('ecer and package quantities persist as base units through receipt and HPP',
      () async {
    final db = await AppDatabase.instance.database;
    final productId = await db.insert('products', {
      'name': 'Mur Baut Ecer Integration',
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

    final ecerQuantity = purchaseQuantityToBaseUnits(
      enteredQuantity: 10,
      packageMode: false,
      packageSize: 144,
    );
    final packageQuantity = purchaseQuantityToBaseUnits(
      enteredQuantity: 2,
      packageMode: true,
      packageSize: 144,
    );

    expect(ecerQuantity, 10);
    expect(packageQuantity, 288);

    final purchases = PurchaseRepository();
    final purchaseId = await purchases.createPurchase(
      invoiceNumber: 'INT-ECER-001',
      purchaseType: 'online',
      marketplace: 'Toko Uji',
      items: [
        {
          'product_id': productId,
          'product_name': 'Mur Baut Ecer Integration',
          'quantity': ecerQuantity,
          'unit_cost': 120,
        },
        {
          'product_id': productId,
          'product_name': 'Mur Baut Ecer Integration',
          'quantity': packageQuantity,
          'unit_cost': 100,
        },
      ],
    );

    final purchaseItems = await db.query(
      'purchase_items',
      where: 'purchase_id = ?',
      whereArgs: [purchaseId],
      orderBy: 'id ASC',
    );
    expect(purchaseItems, hasLength(2));
    expect(purchaseItems[0]['quantity'], 10);
    expect(purchaseItems[0]['subtotal'], 1200);
    expect(purchaseItems[1]['quantity'], 288);
    expect(purchaseItems[1]['subtotal'], 28800);

    final receiptQuantities = {
      purchaseItems[0]['id'] as int: 10,
      purchaseItems[1]['id'] as int: 288,
    };
    await purchases.receivePurchaseItems(
      purchaseId: purchaseId,
      receivedQuantities: receiptQuantities,
      packageBreakdowns: {
        purchaseItems[0]['id'] as int: {
          'sealedPackages': 0,
          'looseQuantity': 10,
        },
        purchaseItems[1]['id'] as int: {
          'sealedPackages': 2,
          'looseQuantity': 0,
        },
      },
      sellingPrices: {
        purchaseItems[0]['id'] as int: 350,
        purchaseItems[1]['id'] as int: 350,
      },
    );

    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['stock'], 298);
    expect(product['selling_price'], 350);

    final batches = await db.query(
      'inventory_cost_batches',
      where: 'product_id = ? AND quantity_remaining > 0',
      whereArgs: [productId],
    );
    expect(
      batches.fold<int>(
        0,
        (sum, row) => sum + (row['quantity_remaining'] as int),
      ),
      298,
    );
    expect(
      batches.fold<int>(
        0,
        (sum, row) =>
            sum +
            (row['quantity_remaining'] as int) * (row['unit_cost'] as int),
      ),
      30000,
    );

    final packageSummary =
        await ProductPackageStockRepository().getSummary(productId);
    expect(packageSummary['sealed_package_count'], 2);
    expect(packageSummary['opened_package_quantity'], 10);
    expect(packageSummary['physical_quantity'], 298);
    expect(packageSummary['is_reconciled'], isTrue);

    final receivedItems = await db.query(
      'purchase_items',
      where: 'purchase_id = ?',
      whereArgs: [purchaseId],
      orderBy: 'id ASC',
    );
    expect(receivedItems[0]['quantity_received'], 10);
    expect(receivedItems[0]['received_cost_total'], 1200);
    expect(receivedItems[1]['quantity_received'], 288);
    expect(receivedItems[1]['received_cost_total'], 28800);
  });
}
