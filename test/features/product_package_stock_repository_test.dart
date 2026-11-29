import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show databaseFactory, getDatabasesPath;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/products/data/product_package_stock_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory = await Directory.systemTemp.createTemp('bengkelku_package_test_');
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

  Future<int> createProduct({required int stock}) async {
    final db = await AppDatabase.instance.database;
    return db.insert('products', {
      'name': 'Kabel Rem Uji Kemasan',
      'selling_price': 5000,
      'purchase_price': 2000,
      'stock': stock,
      'track_stock': 1,
      'is_active': 1,
    });
  }

  test('fresh schema keeps package tracking disabled for existing products', () async {
    final productId = await createProduct(stock: 792);
    final db = await AppDatabase.instance.database;

    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    final version = (await db.rawQuery('PRAGMA user_version')).single;

    expect(AppDatabase.currentVersion, 49);
    expect(version['user_version'], 49);
    expect(product['package_tracking_enabled'], 0);
    expect(product['package_unit_name'], isNull);
    expect(await db.query('product_package_containers'), isEmpty);
    expect(await db.query('product_package_events'), isEmpty);
  });

  test('activation records sealed packages and opened remainder without changing stock', () async {
    final productId = await createProduct(stock: 792);
    final repository = ProductPackageStockRepository();

    await repository.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );

    final db = await AppDatabase.instance.database;
    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    final containers = await db.query(
      'product_package_containers',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: 'id',
    );
    final summary = await repository.getSummary(productId);

    expect(product['stock'], 792);
    expect(product['package_tracking_enabled'], 1);
    expect(product['package_unit_name'], 'gross');
    expect(product['package_size'], 144);
    expect(product['base_unit_name'], 'biji');
    expect(containers, hasLength(6));
    expect(containers.where((row) => row['status'] == 'sealed'), hasLength(5));
    expect(containers.where((row) => row['status'] == 'open').single['quantity_remaining'], 72);
    expect(summary['sealed_package_count'], 5);
    expect(summary['opened_package_quantity'], 72);
    expect(summary['physical_quantity'], 792);
    expect(summary['is_reconciled'], isTrue);
    expect(
      await db.query(
        'product_package_events',
        where: 'product_id = ?',
        whereArgs: [productId],
      ),
      hasLength(2),
    );
  });

  test('activation rejects a physical count that differs from system stock atomically', () async {
    final productId = await createProduct(stock: 792);
    final repository = ProductPackageStockRepository();

    await expectLater(
      repository.activate(
        productId: productId,
        packageUnitName: 'gross',
        packageSize: 144,
        baseUnitName: 'biji',
        sealedPackageCount: 5,
        openedPackageQuantity: 71,
        confirmPhysicalCount: true,
      ),
      throwsA(isA<StateError>()),
    );

    final db = await AppDatabase.instance.database;
    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['stock'], 792);
    expect(product['package_tracking_enabled'], 0);
    expect(await db.query('product_package_containers'), isEmpty);
    expect(await db.query('product_package_events'), isEmpty);
  });

  test('activation requires explicit confirmation and admin permission', () async {
    final productId = await createProduct(stock: 144);
    final repository = ProductPackageStockRepository();

    await expectLater(
      repository.activate(
        productId: productId,
        packageUnitName: 'bungkus',
        packageSize: 144,
        baseUnitName: 'biji',
        sealedPackageCount: 1,
        openedPackageQuantity: 0,
        confirmPhysicalCount: false,
      ),
      throwsA(isA<StateError>()),
    );

    AuthSession.instance.signIn({
      'id': 2,
      'role': 'cashier',
      'display_name': 'Kasir Pengujian',
    });
    await expectLater(
      repository.activate(
        productId: productId,
        packageUnitName: 'bungkus',
        packageSize: 144,
        baseUnitName: 'biji',
        sealedPackageCount: 1,
        openedPackageQuantity: 0,
        confirmPhysicalCount: true,
      ),
      throwsA(isA<StateError>()),
    );

    final db = await AppDatabase.instance.database;
    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['package_tracking_enabled'], 0);
    expect(await db.query('product_package_containers'), isEmpty);
  });

  test('summary marks an enabled package ledger out of sync with canonical stock', () async {
    final productId = await createProduct(stock: 144);
    final repository = ProductPackageStockRepository();

    await repository.activate(
      productId: productId,
      packageUnitName: 'bungkus',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 1,
      openedPackageQuantity: 0,
      confirmPhysicalCount: true,
    );

    final db = await AppDatabase.instance.database;
    await db.update(
      'products',
      {'stock': 143},
      where: 'id = ?',
      whereArgs: [productId],
    );

    final summary = await repository.getSummary(productId);
    expect(summary['physical_quantity'], 144);
    expect(summary['is_reconciled'], isFalse);
  });
}
