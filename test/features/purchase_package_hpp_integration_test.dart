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
import 'package:bengkelku_pos/features/reports/data/report_repository.dart';
import 'package:bengkelku_pos/features/sales/data/sale_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory = await Directory.systemTemp.createTemp('bengkelku_purchase_flow_');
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

  test('purchase receipt, package ledger, sale FIFO cost and valuation stay aligned', () async {
    final db = await AppDatabase.instance.database;
    final productId = await db.insert('products', {
      'name': 'Mur Baut Integrasi',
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
      invoiceNumber: 'INT-PACK-001',
      purchaseType: 'online',
      marketplace: 'Toko Uji',
      items: [{
        'product_id': productId,
        'product_name': 'Mur Baut Integrasi',
        'quantity': 154,
        'unit_cost': 100,
      }],
    );
    final purchaseItem = (await db.query(
      'purchase_items',
      where: 'purchase_id = ?',
      whereArgs: [purchaseId],
      limit: 1,
    )).single;

    await purchases.receivePurchaseItems(
      purchaseId: purchaseId,
      receivedQuantities: {purchaseItem['id'] as int: 154},
      packageBreakdowns: {
        purchaseItem['id'] as int: {
          'sealedPackages': 1,
          'looseQuantity': 10,
        },
      },
    );

    var packageSummary = await ProductPackageStockRepository().getSummary(productId);
    expect(packageSummary['sealed_package_count'], 1);
    expect(packageSummary['opened_package_quantity'], 10);
    expect(packageSummary['physical_quantity'], 154);
    expect(packageSummary['is_reconciled'], isTrue);

    final batchesAfterReceipt = await db.query(
      'inventory_cost_batches',
      where: 'product_id = ? AND quantity_remaining > 0',
      whereArgs: [productId],
    );
    expect(batchesAfterReceipt.fold<int>(
      0, (sum, row) => sum + (row['quantity_remaining'] as int)), 154);
    expect(batchesAfterReceipt.fold<int>(
      0, (sum, row) => sum +
          (row['quantity_remaining'] as int) * (row['unit_cost'] as int)), 15400);

    await SaleRepository().checkout(
      items: [{
        'product_id': productId,
        'quantity': 10,
        'unit_price': 250,
      }],
      paid: 2500,
    );

    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    packageSummary = await ProductPackageStockRepository().getSummary(productId);
    expect(product['stock'], 144);
    expect(packageSummary['sealed_package_count'], 1);
    expect(packageSummary['opened_package_quantity'], 0);
    expect(packageSummary['physical_quantity'], 144);
    expect(packageSummary['is_reconciled'], isTrue);

    final saleItem = (await db.query('sale_items', limit: 1)).single;
    expect(saleItem['purchase_price'], 100);
    final valuation = await ReportRepository().getCurrentStockValuation();
    expect(valuation['stock_quantity'], 144);
    expect(valuation['cost_value'], 14400);

    final details = await ReportRepository().getCurrentStockValuationItems();
    final detail = details.singleWhere((row) => row['product_id'] == productId);
    expect(detail['stock'], 144);
    expect(detail['cost_value'], 14400);
    expect(detail['sealed_package_count'], 1);
    expect(detail['opened_package_quantity'], 0);
    expect(detail['unit'], 'biji');
  });
}
