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
        await Directory.systemTemp.createTemp('bengkelku_variant_purchase_');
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

  test('variant purchase uses variant stock and does not require parent package breakdown',
      () async {
    final db = await AppDatabase.instance.database;
    final productId = await db.insert('products', {
      'name': 'Kampas Rem dengan Varian',
      'selling_price': 25000,
      'purchase_price': 0,
      'stock': 0,
      'track_stock': 1,
      'is_active': 1,
    });
    await ProductPackageStockRepository().activate(
      productId: productId,
      packageUnitName: 'dus',
      packageSize: 10,
      baseUnitName: 'pcs',
      sealedPackageCount: 0,
      openedPackageQuantity: 0,
      confirmPhysicalCount: true,
    );
    final variantId = await db.insert('product_variants', {
      'product_id': productId,
      'name': 'Tipe A',
      'purchase_price': 12000,
      'selling_price': 25000,
      'stock': 0,
      'track_stock': 1,
      'is_active': 1,
    });

    final purchases = PurchaseRepository();
    final purchaseId = await purchases.createPurchase(
      invoiceNumber: 'REG-VARIANT-001',
      purchaseType: 'online',
      marketplace: 'Toko Uji',
      items: [
        {
          'product_id': productId,
          'variant_id': variantId,
          'product_name': 'Kampas Rem dengan Varian - Tipe A',
          'quantity': 5,
          'unit_cost': 12000,
        },
        {
          'product_id': productId,
          'variant_id': null,
          'product_name': 'Kampas Rem dengan Varian',
          'quantity': 10,
          'unit_cost': 10000,
        },
      ],
    );

    final purchaseItems = await purchases.getPurchaseItems(purchaseId);
    expect(purchaseItems, hasLength(2));
    final variantItem = purchaseItems.firstWhere((item) => item['variant_id'] != null);
    final parentItem = purchaseItems.firstWhere((item) => item['variant_id'] == null);
    expect(variantItem['package_tracking_enabled'], 0);
    expect(parentItem['package_tracking_enabled'], 1);

    await purchases.receivePurchaseItems(
      purchaseId: purchaseId,
      receivedQuantities: {
        variantItem['id'] as int: 5,
        parentItem['id'] as int: 10,
      },
      packageBreakdowns: {
        parentItem['id'] as int: {
          'sealedPackages': 0,
          'looseQuantity': 10,
        },
      },
    );

    final variant = (await db.query(
      'product_variants',
      where: 'id = ?',
      whereArgs: [variantId],
      limit: 1,
    )).single;
    expect(variant['stock'], 5);

    final parent = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(parent['stock'], 10);

    final packageSummary =
        await ProductPackageStockRepository().getSummary(productId);
    expect(packageSummary['physical_quantity'], 10);
    expect(packageSummary['is_reconciled'], isTrue);
  });
}
