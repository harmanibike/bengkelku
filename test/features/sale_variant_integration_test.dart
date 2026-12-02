import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/sales/data/sale_repository.dart';
import 'package:bengkelku_pos/features/sales/data/sale_return_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory = await Directory.systemTemp.createTemp('bengkelku_sale_variant_');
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

  Future<List<int>> createVariantStock() async {
    final db = await AppDatabase.instance.database;
    final productId = await db.insert('products', {
      'name': 'Oli Uji',
      'selling_price': 0,
      'purchase_price': 0,
      'stock': 100,
      'track_stock': 1,
      'is_active': 1,
    });
    final variantId = await db.insert('product_variants', {
      'product_id': productId,
      'name': '0.8 Liter',
      'sku': 'OLI-08',
      'barcode': '899000000008',
      'purchase_price': 200,
      'selling_price': 500,
      'wholesale_price': 450,
      'stock': 10,
      'track_stock': 1,
      'is_active': 1,
    });
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'variant_id': variantId,
      'batch_code': 'VARIANT-TEST',
      'quantity_received': 10,
      'quantity_remaining': 10,
      'unit_cost': 200,
      'received_at': DateTime.now().toIso8601String(),
    });
    return [productId, variantId];
  }

  test('cashier search exposes variant barcode and checkout deducts variant stock and HPP batch', () async {
    final ids = await createVariantStock();
    final productId = ids[0], variantId = ids[1];
    final db = await AppDatabase.instance.database;
    final results = await SaleRepository().getSellableProducts(keyword: '899000000008');
    final variant = results.singleWhere((row) => row['variant_id'] == variantId);
    expect(variant['id'], productId);
    expect(variant['selling_price'], 500);

    final saleId = await SaleRepository().checkout(
      items: [{
        'product_id': productId,
        'variant_id': variantId,
        'product_name': 'Oli Uji - 0.8 Liter',
        'quantity': 2,
        'unit_price': 500,
      }],
      paid: 1000,
    );

    final parent = (await db.query('products', where: 'id = ?', whereArgs: [productId])).single;
    final owner = (await db.query('product_variants', where: 'id = ?', whereArgs: [variantId])).single;
    final item = (await db.query('sale_items', where: 'sale_id = ?', whereArgs: [saleId])).single;
    final batch = (await db.query('inventory_cost_batches', where: 'variant_id = ?', whereArgs: [variantId])).single;
    final movement = (await db.query('stock_movements',
      where: "reference_type = 'sale' AND reference_id = ?",
      whereArgs: [saleId])).single;

    expect(parent['stock'], 100);
    expect(owner['stock'], 8);
    expect(item['variant_id'], variantId);
    expect(batch['quantity_remaining'], 8);
    expect(movement['variant_id'], variantId);
  });

  test('variant sale return restores variant stock and original HPP batch', () async {
    final ids = await createVariantStock();
    final productId = ids[0], variantId = ids[1];
    final db = await AppDatabase.instance.database;
    final saleId = await SaleRepository().checkout(
      items: [{
        'product_id': productId,
        'variant_id': variantId,
        'product_name': 'Oli Uji - 0.8 Liter',
        'quantity': 2,
        'unit_price': 500,
      }],
      paid: 1000,
    );
    final item = (await db.query('sale_items',
      where: 'sale_id = ?', whereArgs: [saleId])).single;

    await SaleReturnRepository().createReturn(
      saleId: saleId,
      items: [{'sale_item_id': item['id'], 'quantity': 1}],
      refundAmount: 500,
    );

    final parent = (await db.query('products', where: 'id = ?', whereArgs: [productId])).single;
    final owner = (await db.query('product_variants', where: 'id = ?', whereArgs: [variantId])).single;
    final batch = (await db.query('inventory_cost_batches', where: 'variant_id = ?', whereArgs: [variantId])).single;
    final movement = (await db.query('stock_movements',
      where: "reference_type = 'sale_return'")).single;

    expect(parent['stock'], 100);
    expect(owner['stock'], 9);
    expect(batch['quantity_remaining'], 9);
    expect(movement['variant_id'], variantId);
  });

  test('cancelling variant sale restores variant stock and original HPP batch', () async {
    final ids = await createVariantStock();
    final productId = ids[0], variantId = ids[1];
    final db = await AppDatabase.instance.database;
    final saleId = await SaleRepository().checkout(
      items: [{
        'product_id': productId,
        'variant_id': variantId,
        'product_name': 'Oli Uji - 0.8 Liter',
        'quantity': 3,
        'unit_price': 500,
      }],
      paid: 1500,
    );

    await SaleRepository().cancelSale(id: saleId, reason: 'Uji pembatalan varian');

    final parent = (await db.query('products', where: 'id = ?', whereArgs: [productId])).single;
    final owner = (await db.query('product_variants', where: 'id = ?', whereArgs: [variantId])).single;
    final batch = (await db.query('inventory_cost_batches', where: 'variant_id = ?', whereArgs: [variantId])).single;
    final movement = (await db.query('stock_movements',
      where: "reference_type = 'sale_cancel' AND reference_id = ?",
      whereArgs: [saleId])).single;

    expect(parent['stock'], 100);
    expect(owner['stock'], 10);
    expect(batch['quantity_remaining'], 10);
    expect(movement['variant_id'], variantId);
  });
}
