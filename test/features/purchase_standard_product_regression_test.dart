import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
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
        await Directory.systemTemp.createTemp('bengkelku_standard_purchase_');
    await databaseFactory.setDatabasesPath(testDirectory.path);
    pathProviderChannel.setMockMethodCallHandler(
      (call) async => testDirectory.path,
    );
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

  test('standard untracked-package product purchase needs no package breakdown',
      () async {
    final db = await AppDatabase.instance.database;
    final productId = await db.insert('products', {
      'name': 'Oli Mesin Standar',
      'selling_price': 50000,
      'purchase_price': 0,
      'stock': 0,
      'track_stock': 1,
      'is_active': 1,
    });

    final purchases = PurchaseRepository();
    final purchaseId = await purchases.createPurchase(
      invoiceNumber: 'REG-STANDARD-001',
      purchaseType: 'online',
      marketplace: 'Toko Uji',
      items: [
        {
          'product_id': productId,
          'product_name': 'Oli Mesin Standar',
          'quantity': 3,
          'unit_cost': 30000,
        },
      ],
    );

    final item = (await db.query(
      'purchase_items',
      where: 'purchase_id = ?',
      whereArgs: [purchaseId],
      limit: 1,
    )).single;

    await purchases.receivePurchaseItems(
      purchaseId: purchaseId,
      receivedQuantities: {item['id'] as int: 3},
    );

    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['stock'], 3);
    expect(product['purchase_price'], 30000);

    final batches = await db.query(
      'inventory_cost_batches',
      where: 'purchase_item_id = ?',
      whereArgs: [item['id']],
    );
    expect(
      batches.fold<int>(
        0,
        (sum, row) => sum + (row['quantity_remaining'] as int),
      ),
      3,
    );
    expect(
      batches.fold<int>(
        0,
        (sum, row) =>
            sum +
            (row['quantity_remaining'] as int) * (row['unit_cost'] as int),
      ),
      90000,
    );
    expect(
      await db.query(
        'product_package_containers',
        where: 'product_id = ?',
        whereArgs: [productId],
      ),
      isEmpty,
    );
  });
}
