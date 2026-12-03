import 'package:flutter/material.dart';

import '../data/product_repository.dart';

class StockMovementPage extends StatefulWidget {
  const StockMovementPage({super.key});

  @override
  State<StockMovementPage> createState() => _StockMovementPageState();
}

class _StockMovementPageState extends State<StockMovementPage> {
  final _repository = ProductRepository();
  final _search = TextEditingController();
  String _type = 'all';
  String _historyMode = 'stock';
  late Future<List<Map<String, Object?>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Map<String, Object?>>> _load() => _historyMode == 'packages'
      ? _repository.getPackageEvents(keyword: _search.text)
      : _repository.getStockMovements(keyword: _search.text, movementType: _type);

  void _refresh() => setState(() => _future = _load());

  String _date(Object? value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return value?.toString() ?? '';
    final day = parsed.day.toString().padLeft(2, '0');
    final month = parsed.month.toString().padLeft(2, '0');
    final hour = parsed.hour.toString().padLeft(2, '0');
    final minute = parsed.minute.toString().padLeft(2, '0');
    return '$day/$month/${parsed.year} $hour:$minute';
  }

  String _reference(Object? value) {
    switch (value?.toString()) {
      case 'purchase': return 'Pembelian';
      case 'purchase_return': return 'Retur pembelian';
      case 'purchase_cancel': return 'Pembatalan pembelian';
      case 'sale': return 'Penjualan';
      case 'sale_cancel': return 'Pembatalan penjualan';
      case 'manual_adjustment': return 'Penyesuaian manual';
      case 'initial_stock': return 'Stok awal';
      case 'service': return 'Servis';
      default: return value?.toString().replaceAll('_', ' ') ?? 'Pergerakan stok';
    }
  }

  String _packageEventLabel(Object? value) {
    switch (value?.toString()) {
      case 'tracking_activated': return 'Pelacakan kemasan diaktifkan';
      case 'opening_balance_open': return 'Saldo awal kemasan terbuka';
      case 'package_opened_for_sale': return 'Kemasan dibuka untuk penjualan';
      case 'sale_out': return 'Isi kemasan terjual';
      case 'sale_cancel_restore': return 'Isi dipulihkan dari pembatalan penjualan';
      case 'sale_return_restore': return 'Isi dipulihkan dari retur penjualan';
      case 'legacy_sale_return_restore': return 'Retur penjualan lama dipulihkan';
      case 'service_part_out': return 'Isi kemasan dipakai untuk servis';
      case 'service_part_restore': return 'Isi dipulihkan dari pembatalan servis';
      case 'purchase_receipt_sealed': return 'Kemasan utuh diterima';
      case 'purchase_receipt_loose': return 'Barang lepas diterima';
      case 'purchase_receipt_cancelled': return 'Penerimaan pembelian dibatalkan';
      case 'purchase_return_sealed': return 'Kemasan utuh diretur ke pemasok';
      case 'purchase_return_loose': return 'Barang lepas diretur ke pemasok';
      case 'purchase_return_cancelled': return 'Retur pembelian dibatalkan';
      case 'manual_adjustment_in_sealed': return 'Penyesuaian masuk: kemasan utuh';
      case 'manual_adjustment_in_loose': return 'Penyesuaian masuk: barang lepas';
      case 'manual_adjustment_package_opened': return 'Kemasan dibuka untuk penyesuaian';
      case 'manual_adjustment_out': return 'Penyesuaian keluar';
      case 'stock_opname_sealed_in': return 'Opname: kemasan utuh bertambah';
      case 'stock_opname_sealed_out': return 'Opname: kemasan utuh berkurang';
      case 'stock_opname_opened_in': return 'Opname: isi terbuka bertambah';
      case 'stock_opname_opened_out': return 'Opname: isi terbuka berkurang';
      default: return value?.toString().replaceAll('_', ' ') ?? 'Aktivitas kemasan';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Audit Stok')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: TextField(
              controller: _search,
              onChanged: (_) => _refresh(),
              decoration: InputDecoration(
                hintText: 'Cari produk, varian, SKU, atau keterangan',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: 'Bersihkan pencarian',
                  onPressed: () { _search.clear(); _refresh(); },
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'stock', label: Text('Pergerakan stok')),
                ButtonSegment(value: 'packages', label: Text('Riwayat kemasan')),
              ],
              selected: {_historyMode},
              onSelectionChanged: (value) {
                setState(() { _historyMode = value.first; _future = _load(); });
              },
            ),
          ),
          if (_historyMode == 'stock')
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'all', label: Text('Semua')),
                  ButtonSegment(value: 'in', label: Text('Masuk')),
                  ButtonSegment(value: 'out', label: Text('Keluar')),
                ],
                selected: {_type},
                onSelectionChanged: (value) {
                  setState(() { _type = value.first; _future = _load(); });
                },
              ),
            ),
          Expanded(
            child: FutureBuilder<List<Map<String, Object?>>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(child: Text('Gagal memuat riwayat stok: ${snapshot.error}'));
                }
                final rows = snapshot.data ?? [];
                if (rows.isEmpty) return const Center(child: Text('Belum ada riwayat pergerakan stok.'));
                return RefreshIndicator(
                  onRefresh: () async => _refresh(),
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final isPackage = _historyMode == 'packages';
                      final incoming = row['movement_type']?.toString() == 'in';
                      final qty = (row['quantity'] as num?)?.toInt() ?? 0;
                      final before = (row['stock_before'] as num?)?.toInt() ?? 0;
                      final after = (row['stock_after'] as num?)?.toInt() ?? 0;
                      final unit = row['product_unit']?.toString() ?? 'pcs';
                      final notes = row['notes']?.toString();
                      final containerId = row['container_id'];
                      final containerStatus = row['current_container_status']?.toString();
                      final subtitle = isPackage
                          ? '${_packageEventLabel(row['event_type'])} • ${_date(row['created_at'])}'
                              '${containerId == null ? '' : '\nWadah #$containerId • kondisi saat ini: ${containerStatus ?? 'tidak tersedia'}'}'
                              '${row['reference_type'] == null ? '' : '\nReferensi: ${_reference(row['reference_type'])} #${row['reference_id'] ?? '-'}'}'
                              '${notes == null || notes.isEmpty ? '' : '\n$notes'}'
                          : '${_reference(row['reference_type'])} • ${_date(row['created_at'])}\nStok: $before → $after $unit${notes == null || notes.isEmpty ? '' : '\n$notes'}';
                      return ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                        leading: CircleAvatar(
                          radius: 17,
                          backgroundColor: isPackage
                              ? Colors.blue.withValues(alpha: .10)
                              : incoming ? Colors.green.withValues(alpha: .12) : Colors.red.withValues(alpha: .10),
                          child: Icon(
                            isPackage ? Icons.inventory_2_outlined : incoming ? Icons.south_west : Icons.north_east,
                            color: isPackage ? Colors.blue : incoming ? Colors.green : Colors.red,
                            size: 18,
                          ),
                        ),
                        title: Text(
                          [row['product_name'], row['variant_name']]
                              .where((value) => value != null && value.toString().isNotEmpty).join(' - '),
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                        subtitle: Text(subtitle, style: const TextStyle(fontSize: 11, height: 1.35)),
                        isThreeLine: true,
                        trailing: Text(
                          isPackage ? '$qty $unit' : '${incoming ? '+' : '-'}$qty $unit',
                          textAlign: TextAlign.end,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: isPackage ? Colors.blue : incoming ? Colors.green : Colors.red,
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(_historyMode == 'packages' ? 'Maksimal 300 aktivitas kemasan terbaru. Status wadah menunjukkan kondisi saat ini.' : 'Menampilkan maksimal 300 pergerakan stok terbaru.', style: TextStyle(fontSize: 10, color: Colors.grey)),
          ),
        ],
      ),
    );
  }
}
