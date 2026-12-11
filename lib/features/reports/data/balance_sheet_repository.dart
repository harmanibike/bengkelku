import 'package:sqflite/sqflite.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/database/app_database.dart';
import 'report_repository.dart';
import '../../assets/data/asset_inventory_repository.dart';

class BalanceSheetRepository {
  static const _settingsKey = 'balance_sheet_opening_v1';
  Future<Database> get _db => AppDatabase.instance.database;

  Future<Map<String, int>> getOpeningBalances() async {
    AuthSession.instance.requireCashierOrAdmin('Neraca hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final rows = await db.query('app_settings', columns: ['setting_value'],
      where: 'setting_key = ?', whereArgs: [_settingsKey], limit: 1);
    final raw = rows.isEmpty ? null : rows.first['setting_value']?.toString();
    final decoded = <String, int>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final parts = raw.split(',');
        for (final part in parts) {
          final pair = part.split(':');
          if (pair.length == 2) decoded[pair[0]] = int.tryParse(pair[1]) ?? 0;
        }
      } catch (_) {}
    }
    return {
      for (final key in _keys) key: decoded[key] ?? 0,
    };
  }

  static const _keys = [
    'cash', 'bank', 'other_assets', 'fixed_assets',
    'depreciation', 'other_liabilities', 'capital',
  ];

  Future<void> saveOpeningBalances(Map<String, int> values) async {
    AuthSession.instance.requireAdmin('Saldo awal neraca hanya dapat diubah Admin.');
    final db = await _db;
    const maximumBalance = 9000000000000000;
    for (final key in _keys) {
      final value = values[key] ?? 0;
      if (value < 0 || value > maximumBalance) {
        throw ArgumentError('Saldo awal $key harus antara Rp0 dan Rp9.000.000.000.000.000.');
      }
    }
    final openingFixedAssets = values['fixed_assets'] ?? 0;
    final accumulatedDepreciation = values['depreciation'] ?? 0;
    if (accumulatedDepreciation > openingFixedAssets) {
      throw ArgumentError(
        'Akumulasi penyusutan saldo awal tidak boleh melebihi harga perolehan aset tetap.',
      );
    }
    final safe = {for (final key in _keys) key: values[key] ?? 0};
    final encoded = _keys.map((key) => '$key:${safe[key]}').join(',');
    await db.insert('app_settings', {
      'setting_key': _settingsKey,
      'setting_value': encoded,
      'updated_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Neraca tetap memasukkan stok yang masih ada walaupun master produk
  /// dinonaktifkan. Status aktif hanya mengatur penjualan, bukan kepemilikan aset.
  Future<int> _getInventoryAssetValue(Database db) async {
    final rows = await db.rawQuery("""
      SELECT COALESCE(SUM(value), 0) AS total FROM (
        SELECT CASE
          WHEN COALESCE(b.batch_qty, 0) < p.stock
            THEN COALESCE(b.batch_value, 0)
              + (p.stock - COALESCE(b.batch_qty, 0)) * p.purchase_price
          ELSE COALESCE(b.batch_value, 0)
        END AS value
        FROM products p
        LEFT JOIN (
          SELECT product_id, SUM(quantity_remaining) AS batch_qty,
            SUM(quantity_remaining * unit_cost) AS batch_value
          FROM inventory_cost_batches
          WHERE quantity_remaining > 0 AND variant_id IS NULL
          GROUP BY product_id
        ) b ON b.product_id = p.id
        WHERE p.track_stock = 1 AND p.stock > 0

        UNION ALL

        SELECT CASE
          WHEN COALESCE(b.batch_qty, 0) < v.stock
            THEN COALESCE(b.batch_value, 0)
              + (v.stock - COALESCE(b.batch_qty, 0)) * v.purchase_price
          ELSE COALESCE(b.batch_value, 0)
        END AS value
        FROM product_variants v
        LEFT JOIN (
          SELECT variant_id, SUM(quantity_remaining) AS batch_qty,
            SUM(quantity_remaining * unit_cost) AS batch_value
          FROM inventory_cost_batches
          WHERE quantity_remaining > 0 AND variant_id IS NOT NULL
          GROUP BY variant_id
        ) b ON b.variant_id = v.id
        WHERE v.track_stock = 1 AND v.stock > 0
      )
    """);
    return (rows.first['total'] as num?)?.toInt() ?? 0;
  }

  Future<Map<String, Object?>> getBalanceSheet() async {
    AuthSession.instance.requireCashierOrAdmin('Neraca hanya dapat diakses Admin dan Kasir.');
    final db = await _db;
    final opening = await getOpeningBalances();
    final cashRows = await db.rawQuery("""
      SELECT
        COALESCE(SUM(CASE WHEN transaction_type='income' THEN amount ELSE -amount END),0) AS total,
        COALESCE(SUM(CASE WHEN LOWER(COALESCE(payment_method,'cash')) IN ('cash','tunai')
          THEN CASE WHEN transaction_type='income' THEN amount ELSE -amount END ELSE 0 END),0) AS cash,
        COALESCE(SUM(CASE WHEN LOWER(COALESCE(payment_method,'cash')) NOT IN ('cash','tunai')
          THEN CASE WHEN transaction_type='income' THEN amount ELSE -amount END ELSE 0 END),0) AS bank
      FROM cash_transactions
      WHERE COALESCE(reference_type,'') NOT IN ('tip','tip_handover')
    """);
    final receivableRows = await db.rawQuery("""
      SELECT
        (SELECT COALESCE(SUM(remaining_payment),0) FROM service_orders
          WHERE remaining_payment > 0 AND service_status != 'cancelled')
        +
        (SELECT COALESCE(SUM(s.total - COALESCE(r.returned,0) - s.paid + COALESCE(r.refunded,0)),0)
          FROM sales s LEFT JOIN (
            SELECT sale_id, SUM(total_amount) AS returned, SUM(refunded_amount) AS refunded
            FROM sale_returns GROUP BY sale_id
          ) r ON r.sale_id=s.id
          WHERE s.payment_status != 'cancelled'
            AND s.total - COALESCE(r.returned,0) - s.paid + COALESCE(r.refunded,0) > 0)
        AS amount
    """);
    final payableRows = await db.rawQuery("""
      SELECT COALESCE(SUM(CASE WHEN total-paid-COALESCE(return_credit,0)>0
        THEN total-paid-COALESCE(return_credit,0) ELSE 0 END),0) AS amount
      FROM purchases WHERE status='active'
    """);
    final walletRows = await db.rawQuery("""
      SELECT COALESCE(SUM(balance_after),0) AS amount FROM customer_wallet_ledger current
      WHERE current.id=(SELECT MAX(latest.id) FROM customer_wallet_ledger latest
        WHERE latest.customer_id=current.customer_id)
    """);
    final tipRows = await db.rawQuery("""
      SELECT COALESCE(SUM(amount),0) AS amount FROM tip_transactions WHERE status='held'
    """);
    final capitalRows = await db.rawQuery("""
      SELECT COALESCE(SUM(CASE WHEN category='Modal Awal' THEN amount
        WHEN category='Tarik Modal' THEN -amount ELSE 0 END),0) AS amount
      FROM cash_transactions WHERE category IN ('Modal Awal','Tarik Modal')
    """);
    final inventory = await _getInventoryAssetValue(db);
    final now = DateTime.now();
    final profit = await ReportRepository().getSummary(
      start: DateTime(2000), end: DateTime(now.year, now.month, now.day).add(const Duration(days: 1)),
    );

    int val(Map<String, Object?> row, String key) => (row[key] as num?)?.toInt() ?? 0;
    final cash = opening['cash']! + val(cashRows.first, 'cash');
    final bank = opening['bank']! + val(cashRows.first, 'bank');
    final receivable = val(receivableRows.first, 'amount');
    final otherAssets = opening['other_assets']!;
    final assetRepository = AssetInventoryRepository();
    final registeredAssetBookValue = await assetRepository.getNetBookValue(asOf: now);
    final accumulatedAssetDepreciation = await assetRepository.getAccumulatedDepreciation(asOf: now);
    final openingFixedAssets = (opening['fixed_assets']! - opening['depreciation']!).clamp(0, 9000000000000000);
    final fixedAssets = openingFixedAssets + registeredAssetBookValue;
    final totalAssets = cash + bank + inventory + receivable + otherAssets + fixedAssets;
    final supplierPayable = val(payableRows.first, 'amount');
    final customerDeposit = val(walletRows.first, 'amount');
    final heldTips = val(tipRows.first, 'amount');
    final otherLiabilities = opening['other_liabilities']!;
    final totalLiabilities = supplierPayable + customerDeposit + heldTips + otherLiabilities;
    final capital = opening['capital']! + val(capitalRows.first, 'amount');
    final retainedProfitBeforeDepreciation =
        (profit['profit_after_recorded_operating_expense'] as num?)?.toInt() ?? 0;
    final retainedProfit = retainedProfitBeforeDepreciation - accumulatedAssetDepreciation;
    final totalEquity = capital + retainedProfit;
    return {
      'as_of': now,
      'opening': opening,
      'cash': cash, 'bank': bank, 'inventory': inventory, 'receivable': receivable,
      'other_assets': otherAssets, 'fixed_assets': fixedAssets,
      'opening_fixed_assets': openingFixedAssets,
      'registered_asset_book_value': registeredAssetBookValue,
      'accumulated_asset_depreciation': accumulatedAssetDepreciation,
      'total_assets': totalAssets,
      'supplier_payable': supplierPayable, 'customer_deposit': customerDeposit,
      'held_tips': heldTips, 'other_liabilities': otherLiabilities,
      'total_liabilities': totalLiabilities, 'capital': capital,
      'retained_profit_before_depreciation': retainedProfitBeforeDepreciation,
      'retained_profit': retainedProfit, 'total_equity': totalEquity,
      'total_liabilities_equity': totalLiabilities + totalEquity,
      'difference': totalAssets - totalLiabilities - totalEquity,
      'inventory_is_estimate': true,
      'inventory_includes_inactive_products': true,
    };
  }
}
