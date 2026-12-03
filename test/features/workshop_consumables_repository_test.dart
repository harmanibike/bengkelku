import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/consumables/data/workshop_consumables_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory = await Directory.systemTemp.createTemp('bengkelku_consumables_test_');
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

  test('purchase is recorded once as operating expense and usage only reduces stock', () async {
    final repository = WorkshopConsumablesRepository();
    final db = await AppDatabase.instance.database;
    final id = await repository.createItem(name: 'Grease', unit: 'tube', minimumStock: 1);

    await repository.purchaseStock(
      itemId: id,
      quantity: 3.0,
      totalCost: 60000,
      paymentMethod: 'cash',
      notes: 'Pembelian awal',
    );
    expect((await repository.getItems()).single['stock'], 3);

    await repository.useStock(itemId: id, quantity: 0.25, notes: 'Pemakaian bertahap');
    expect((await repository.getItems()).single['stock'], 2.75);

    final expenses = await db.query('cash_transactions',
      where: "reference_type = 'manual_cash' AND category = 'Bahan Habis Pakai'");
    expect(expenses, hasLength(1));
    expect(expenses.single['amount'], 60000);
    expect(expenses.single['transaction_type'], 'expense');

    final events = await repository.getHistory(id);
    expect(events.map((row) => row['event_type']).toList(), ['usage', 'purchase']);
    expect(events.first['stock_after'], 2.75);
    expect(events.last['stock_after'], 3);
  });

  test('rejects usage beyond available stock without creating expense or changing stock', () async {
    final repository = WorkshopConsumablesRepository();
    final db = await AppDatabase.instance.database;
    final id = await repository.createItem(name: 'Kompon Tambal Ban', unit: 'kaleng');
    await repository.purchaseStock(
      itemId: id,
      quantity: 1.0,
      totalCost: 25000,
      paymentMethod: 'bank_transfer',
    );

    await expectLater(
      repository.useStock(itemId: id, quantity: 2),
      throwsA(isA<StateError>()),
    );
    expect((await repository.getItems()).single['stock'], 1);
    expect(await db.query('workshop_consumable_events'), hasLength(1));
    expect(await db.query('cash_transactions'), hasLength(1));
  });

  test('rejects invalid zero quantities and costs', () async {
    final repository = WorkshopConsumablesRepository();
    final id = await repository.createItem(name: 'Cairan Pembersih', unit: 'botol');

    await expectLater(
      repository.purchaseStock(itemId: id, quantity: 0, totalCost: 10000, paymentMethod: 'cash'),
      throwsArgumentError,
    );
    await expectLater(
      repository.purchaseStock(itemId: id, quantity: 1, totalCost: 0, paymentMethod: 'cash'),
      throwsArgumentError,
    );
    await expectLater(
      repository.useStock(itemId: id, quantity: 0),
      throwsArgumentError,
    );
    expect((await repository.getItems()).single['stock'], 0);
  });
}
