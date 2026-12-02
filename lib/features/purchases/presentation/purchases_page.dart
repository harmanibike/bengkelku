import 'package:material_ui/material_ui.dart';

import '../../../core/formatters/currency_input_formatter.dart';

import '../../products/data/product_repository.dart';
import '../data/purchase_quantity_converter.dart';
import '../data/purchase_repository.dart';
import '../data/supplier_repository.dart';
import 'suppliers_page.dart';
import 'purchase_returns_page.dart';
import 'supplier_debts_page.dart';

class PurchasesPage extends StatefulWidget {
  const PurchasesPage({super.key});

  @override
  State<PurchasesPage> createState() => _PurchasesPageState();
}

class _PurchasesPageState extends State<PurchasesPage> {
  final _purchases = PurchaseRepository();
  final _suppliers = SupplierRepository();
  final _products = ProductRepository();
  final _search = TextEditingController();
  late Future<List<Map<String, Object?>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _purchases.getPurchases();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _formatPercent(double value) {
    final formatted = value.toStringAsFixed(2);
    return formatted.replaceFirst(RegExp(r'\\.?0+
    final digits = amount.toString();
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
      out.write(digits[i]);
    }
    return 'Rp$out';
  }

  Future<void> _reload() async {
    final next = _purchases.getPurchases(keyword: _search.text);
    setState(() => _future = next);
    await next;
  }

  Future<void> _createPurchase() async {
    final suppliers = await _suppliers.getSuppliers();
    var products = await _products.getProducts();
    if (!mounted) return;
    final invoice = TextEditingController(text: 'PB-${DateTime.now().millisecondsSinceEpoch}');
    final discount = TextEditingController(text: '0');
    final shipping = TextEditingController(text: '0');
    final packing = TextEditingController(text: '0');
    final insurance = TextEditingController(text: '0');
    final marketplaceFee = TextEditingController(text: '0');
    final transferFee = TextEditingController(text: '0');
    final otherFee = TextEditingController(text: '0');
    final marketplace = TextEditingController();
    final orderNumber = TextEditingController();
    final trackingNumber = TextEditingController();
    final payment = TextEditingController(text: '0');
    final notes = TextEditingController();
    int? supplierId = suppliers.isEmpty ? null : suppliers.first['id'] as int;
    int? productId;
    var variants = <Map<String, Object?>>[];
    int? variantId;
    final productSearch = TextEditingController();
    final qty = TextEditingController(text: '1');
    final cost = TextEditingController(text: '0');
    String purchaseQuantityMode = 'base';
    final items = <Map<String, Object?>>[];
    String purchaseType = 'direct';
    String paymentMethod = 'Tunai';
    String? errorText;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final totalItems = items.fold<int>(0, (sum, item) => sum + (item['subtotal'] as int));
          final totalFees = [shipping, packing, insurance, marketplaceFee, transferFee, otherFee]
              .fold<int>(0, (sum, controller) => sum + parseCurrencyInput(controller.text));
          final grandTotal = totalItems - parseCurrencyInput(discount.text) + totalFees;
          final selectedForQuantity = products.where((p) => p['id'] == productId).toList();
          final selectedProduct = selectedForQuantity.isEmpty ? null : selectedForQuantity.first;
          // Package ledger is tracked at the parent-product level, not per variant.
          final packageTracked = (selectedProduct?['package_tracking_enabled'] as num?)?.toInt() == 1 && (variantId == null || variantId == -1);
          final packageSize = (selectedProduct?['package_size'] as num?)?.toInt() ?? 0;
          final packageName = selectedProduct?['package_unit_name']?.toString() ?? 'kemasan';
          final baseUnitName = selectedProduct?['base_unit_name']?.toString() ?? selectedProduct?['unit']?.toString() ?? 'pcs';
          return AlertDialog(
            title: const Text('Pembelian Baru'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: purchaseType,
                      decoration: const InputDecoration(labelText: 'Jenis pembelian', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'direct', child: Text('Pembelian langsung')),
                        DropdownMenuItem(value: 'online', child: Text('Pembelian online')),
                      ],
                      onChanged: (value) => setDialogState(() => purchaseType = value ?? 'direct'),
                    ),
                    const SizedBox(height: 8),
                    if (purchaseType == 'online') ...[
                      TextField(controller: marketplace, decoration: const InputDecoration(labelText: 'Marketplace / nama toko online *', border: OutlineInputBorder())),
                      const SizedBox(height: 8),
                      TextField(controller: orderNumber, decoration: const InputDecoration(labelText: 'Nomor pesanan', border: OutlineInputBorder())),
                      const SizedBox(height: 8),
                      TextField(controller: trackingNumber, decoration: const InputDecoration(labelText: 'Nomor resi / tracking', border: OutlineInputBorder())),
                      const SizedBox(height: 8),
                    ],
                    TextField(controller: invoice, decoration: const InputDecoration(labelText: 'Nomor faktur *', border: const OutlineInputBorder())),
                    const SizedBox(height: 8),
                    if (purchaseType == 'direct') ...[
                      if (suppliers.isNotEmpty)
                        DropdownButtonFormField<int>(
                          initialValue: supplierId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Pemasok *', border: OutlineInputBorder()),
                          items: suppliers.map((s) => DropdownMenuItem<int>(
                            value: s['id'] as int,
                            child: Text(s['name'] as String? ?? '-'),
                          )).toList(),
                          onChanged: (v) => setDialogState(() => supplierId = v),
                        )
                      else
                        const Text('Tambahkan data pemasok untuk pembelian langsung.',
                          style: TextStyle(fontSize: 12, color: Colors.orange)),
                      const SizedBox(height: 8),
                    ],
                    const Text('Tambah barang', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    TextField(
                      controller: productSearch,
                      decoration: const InputDecoration(
                        labelText: 'Cari produk (nama / SKU / barcode)',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 6),
                    if (productSearch.text.trim().isNotEmpty)
                      ...products.where((p) {
                        final q = productSearch.text.trim().toLowerCase();
                        return ['name', 'sku', 'barcode', 'category', 'brand']
                            .any((key) => (p[key]?.toString().toLowerCase() ?? '').contains(q));
                      }).take(8).map((p) => ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.inventory_2_outlined),
                        title: Text(p['name']?.toString() ?? '-'),
                        subtitle: Text([
                          if ((p['sku']?.toString() ?? '').isNotEmpty) 'SKU ${p['sku']}',
                          if ((p['barcode']?.toString() ?? '').isNotEmpty) 'Barcode ${p['barcode']}',
                          'Stok ${p['stock'] ?? 0}',
                        ].join(' • ')),
                        selected: productId == p['id'],
                        onTap: () async {
                          final selectedId = p['id'] as int;
                          final nextVariants = await _products.getProductVariants(selectedId);
                          if (!context.mounted) return;
                          setDialogState(() {
                            productId = selectedId;
                            purchaseQuantityMode = 'base';
                            qty.text = '1';
                            variants = nextVariants.where((item) => (item['is_active'] as int? ?? 1) == 1).toList();
                            variantId = variants.isEmpty ? null : variants.first['id'] as int;
                            final selectedVariant = variants.isEmpty ? null : variants.first;
                            cost.text = formatCurrencyInput(selectedVariant?['purchase_price'] ?? p['purchase_price'] ?? 0);
                          });
                        },
                      )),
                    if (productSearch.text.trim().isEmpty)
                      const Text('Ketik nama, SKU, atau barcode untuk mencari barang.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    if (productSearch.text.trim().isNotEmpty &&
                        !products.any((p) => ['name', 'sku', 'barcode', 'category', 'brand']
                            .any((key) => (p[key]?.toString().toLowerCase() ?? '').contains(productSearch.text.trim().toLowerCase()))))
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('Produk belum ditemukan. Buat data produk baru untuk barang ini.', style: TextStyle(fontSize: 12, color: Colors.orange)),
                      ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final name = TextEditingController(text: productSearch.text.trim());
                        final sku = TextEditingController();
                        final barcode = TextEditingController();
                        final category = TextEditingController();
                        final brand = TextEditingController();
                        final unit = TextEditingController(text: 'pcs');
                        final purchasePrice = TextEditingController(text: cost.text);
                        try {
                          final created = await showDialog<bool>(
                            context: context,
                            builder: (createContext) => AlertDialog(
                              title: const Text('Buat Produk Baru'),
                              content: SizedBox(
                                width: 440,
                                child: SingleChildScrollView(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Nama produk *', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: sku, decoration: const InputDecoration(labelText: 'SKU (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: barcode, decoration: const InputDecoration(labelText: 'Barcode (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: category, decoration: const InputDecoration(labelText: 'Kategori (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: brand, decoration: const InputDecoration(labelText: 'Merek (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: unit, decoration: const InputDecoration(labelText: 'Satuan', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: purchasePrice, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Harga beli satuan', border: OutlineInputBorder())),
                                      const SizedBox(height: 6),
                                      const Text('Stok awal otomatis 0. Stok baru bertambah saat penerimaan pembelian.', style: TextStyle(fontSize: 11, color: Colors.grey)),
                                    ],
                                  ),
                                ),
                              ),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(createContext, false), child: const Text('Batal')),
                                FilledButton(
                                  onPressed: () => Navigator.pop(createContext, name.text.trim().isNotEmpty),
                                  child: const Text('Buat Produk'),
                                ),
                              ],
                            ),
                          );
                          if (created != true || !context.mounted) return;
                          final normalizedName = name.text.trim().toLowerCase();
                          final normalizedSku = sku.text.trim().toLowerCase();
                          final normalizedBarcode = barcode.text.trim().toLowerCase();
                          final duplicate = products.where((product) {
                            final existingName = (product['name']?.toString() ?? '').trim().toLowerCase();
                            final existingSku = (product['sku']?.toString() ?? '').trim().toLowerCase();
                            final existingBarcode = (product['barcode']?.toString() ?? '').trim().toLowerCase();
                            return existingName == normalizedName ||
                                (normalizedSku.isNotEmpty && existingSku == normalizedSku) ||
                                (normalizedBarcode.isNotEmpty && existingBarcode == normalizedBarcode);
                          }).toList();
                          if (duplicate.isNotEmpty) {
                            final existingName = duplicate.first['name']?.toString() ?? 'Produk yang sudah ada';
                            setDialogState(() => errorText =
                                'Produk "$existingName" sudah terdaftar. Cari dan pilih produk tersebut agar stok tidak terpecah.');
                            return;
                          }
                          final newId = await _products.addProduct(
                            name: name.text.trim(),
                            sku: sku.text,
                            barcode: barcode.text,
                            category: category.text,
                            brand: brand.text,
                            unit: unit.text,
                            purchasePrice: parseCurrencyInput(purchasePrice.text),
                            sellingPrice: 0,
                            initialStock: 0,
                            minimumStock: 0,
                            trackStock: true,
                          );
                          final refreshed = await _products.getProducts();
                          final newProduct = refreshed.firstWhere((p) => p['id'] == newId);
                          final newVariants = await _products.getProductVariants(newId);
                          if (!context.mounted) return;
                          setDialogState(() {
                            products = refreshed;
                            productId = newId;
                            purchaseQuantityMode = 'base';
                            qty.text = '1';
                            variants = newVariants.where((item) => (item['is_active'] as int? ?? 1) == 1).toList();
                            variantId = variants.isEmpty ? null : variants.first['id'] as int;
                            productSearch.text = newProduct['name']?.toString() ?? name.text.trim();
                            cost.text = formatCurrencyInput(purchasePrice.text.isEmpty ? 0 : parseCurrencyInput(purchasePrice.text));
                            errorText = null;
                          });
                        } catch (error) {
                          if (context.mounted) setDialogState(() => errorText = 'Gagal membuat produk: $error');
                        } finally {
                          for (final controller in [name, sku, barcode, category, brand, unit, purchasePrice]) {
                            controller.dispose();
                          }
                        }
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Buat Produk Baru'),
                    ),
                    if (variants.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        initialValue: variantId,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Varian produk', border: const OutlineInputBorder()),
                        items: [
                          const DropdownMenuItem<int>(
                            value: -1,
                            child: Text('Produk utama', overflow: TextOverflow.ellipsis),
                          ),
                          ...variants.map((v) => DropdownMenuItem<int>(
                            value: v['id'] as int,
                            child: Text(v['name']?.toString() ?? '-', overflow: TextOverflow.ellipsis),
                          )),
                        ],
                        onChanged: (v) {
                          setDialogState(() {
                            variantId = v;
                            // Parent stock may use package tracking; variants always use base units.
                            purchaseQuantityMode = 'base';
                            qty.text = '1';
                            final selected = v == -1
                                ? null
                                : variants.firstWhere((item) => item['id'] == v);
                            cost.text = formatCurrencyInput(
                              selected?['purchase_price'] ?? selectedProduct?['purchase_price'] ?? 0,
                            );
                          });
                        },
                      ),
                    ],
                    const SizedBox(height: 8),
                    if (packageTracked && packageSize > 0) ...[
                      DropdownButtonFormField<String>(
                        initialValue: purchaseQuantityMode,
                        decoration: const InputDecoration(labelText: 'Satuan jumlah pembelian', border: OutlineInputBorder()),
                        items: [
                          DropdownMenuItem(value: 'base', child: Text('Ecer / $baseUnitName')),
                          DropdownMenuItem(value: 'package', child: Text('$packageName (isi $packageSize $baseUnitName)')),
                        ],
                        onChanged: (value) => setDialogState(() => purchaseQuantityMode = value ?? 'base'),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        purchaseQuantityMode == 'package'
                          ? 'Jumlah yang dimasukkan adalah jumlah $packageName. Stok akan dikonversi menjadi $baseUnitName.'
                          : 'Jumlah yang dimasukkan adalah jumlah satuan ecer ($baseUnitName).',
                        style: const TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                    ],
                    Row(
                      children: [
                        Expanded(child: TextField(controller: qty, keyboardType: TextInputType.number,
                          decoration: InputDecoration(labelText: packageTracked && purchaseQuantityMode == 'package' ? 'Jumlah $packageName' : 'Jumlah ${packageTracked ? baseUnitName : ''}'.trim(), border: const OutlineInputBorder()))),
                        const SizedBox(width: 8),
                        Expanded(child: TextField(controller: cost, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()],
                          decoration: InputDecoration(labelText: packageTracked ? 'Harga beli per $baseUnitName' : 'Harga beli', border: const OutlineInputBorder()))),
                        IconButton(
                          tooltip: 'Tambahkan barang',
                          onPressed: () {
                            final selectedProducts = products.where((p) => p['id'] == productId).toList();
                            if (selectedProducts.isEmpty) {
                              setDialogState(() => errorText = 'Cari lalu pilih produk terlebih dahulu.');
                              return;
                            }
                            final product = selectedProducts.first;
                            final matches = variants.where((v) => v['id'] == variantId).toList();
                            final selectedVariant = matches.isEmpty ? null : matches.first;
                            final enteredQuantity = int.tryParse(qty.text) ?? 0;
                            final trackedSize = (product['package_tracking_enabled'] as num?)?.toInt() == 1
                                ? (product['package_size'] as num?)?.toInt() ?? 0 : 0;
                            final q = purchaseQuantityToBaseUnits(
                              enteredQuantity: enteredQuantity,
                              packageMode: purchaseQuantityMode == 'package',
                              packageSize: trackedSize,
                            );
                            final price = cost.text.trim().isEmpty ? -1 : parseCurrencyInput(cost.text);
                            if (enteredQuantity <= 0 || q <= 0 || price < 0 || (purchaseQuantityMode == 'package' && trackedSize <= 0) || (variants.isNotEmpty && selectedVariant == null && variantId != -1)) {
                              setDialogState(() => errorText = 'Pilih varian, jumlah, dan harga beli yang valid.');
                              return;
                            }
                            final selectedVariantId = variantId == -1 ? null : variantId;
                            final displayName = selectedVariant == null
                                ? product['name'] as String
                                : '${product['name']} - ${selectedVariant['name']}';
                            // Keep separate purchase lines when their unit costs differ.
                            // Merging them would overwrite the earlier line's HPP.
                            final existing = items.indexWhere((i) =>
                                i['product_id'] == productId &&
                                i['variant_id'] == selectedVariantId &&
                                i['unit_cost'] == price);
                            if (existing >= 0) {
                              final old = items[existing];
                              final nextQty = (old['quantity'] as int) + q;
                              old['quantity'] = nextQty;
                              old['base_unit_name'] = packageTracked ? baseUnitName : (product['unit']?.toString() ?? '');
                              old['unit_cost'] = price;
                              old['subtotal'] = nextQty * price;
                            } else {
                              items.add({
                                'product_id': productId,
                                'variant_id': selectedVariantId,
                                'product_name': displayName,
                                'quantity': q,
                                'base_unit_name': packageTracked ? baseUnitName : (product['unit']?.toString() ?? ''),
                                'unit_cost': price,
                                'discount': 0,
                                'subtotal': q * price,
                              });
                            }
                            errorText = null;
                            setDialogState(() {});
                          },
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                      ],
                    ),
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...items.asMap().entries.map((entry) {
                        final item = entry.value;
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(item['product_name'] as String, style: const TextStyle(fontSize: 13)),
                          subtitle: Text('${item['quantity']} ${item['base_unit_name'] ?? ''} × ${_money(item['unit_cost'])} per satuan'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_money(item['subtotal'])),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: () => setDialogState(() => items.removeAt(entry.key)),
                                icon: const Icon(Icons.close, size: 18),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                    const Divider(),
                    const Text('Biaya tambahan pembelian', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    for (final entry in <MapEntry<String, TextEditingController>>[
                      MapEntry('Ongkos kirim', shipping),
                      MapEntry('Packing', packing),
                      MapEntry('Asuransi', insurance),
                      MapEntry('Admin marketplace', marketplaceFee),
                      MapEntry('Biaya transfer', transferFee),
                      MapEntry('Biaya lainnya', otherFee),
                    ]) ...[
                      TextField(controller: entry.value, keyboardType: TextInputType.number,
                        onChanged: (_) => setDialogState(() {}),
                        inputFormatters: const [CurrencyInputFormatter()],
                        decoration: InputDecoration(labelText: entry.key, border: const OutlineInputBorder(), isDense: true)),
                      const SizedBox(height: 6),
                    ],
                    TextField(controller: discount, keyboardType: TextInputType.number, onChanged: (_) => setDialogState(() {}), inputFormatters: const [CurrencyInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Diskon pembelian', border: const OutlineInputBorder())),
                    const SizedBox(height: 8),
                    Text('Total termasuk biaya tambahan: ${_money(grandTotal)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: paymentMethod,
                      decoration: const InputDecoration(labelText: 'Metode pembayaran', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'Tunai', child: Text('Tunai')),
                        DropdownMenuItem(value: 'Transfer Bank', child: Text('Transfer Bank')),
                      ],
                      onChanged: (value) => setDialogState(() => paymentMethod = value ?? 'Tunai'),
                    ),
                    const SizedBox(height: 8),
                    TextField(controller: payment, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Pembayaran awal', border: const OutlineInputBorder())),
                    const SizedBox(height: 8),
                    TextField(controller: notes, maxLines: 2,
                      decoration: const InputDecoration(labelText: 'Catatan', border: const OutlineInputBorder())),
                    if (errorText != null)
                      Padding(padding: const EdgeInsets.only(top: 8),
                        child: Text(errorText!, style: const TextStyle(color: Colors.red, fontSize: 12))),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
              FilledButton(
                onPressed: () {
                  final d = discount.text.trim().isEmpty ? -1 : parseCurrencyInput(discount.text);
                  final paid = payment.text.trim().isEmpty ? -1 : parseCurrencyInput(payment.text);
                  if (invoice.text.trim().isEmpty || items.isEmpty ||
                      (purchaseType == 'direct' && supplierId == null) ||
                      (purchaseType == 'online' && marketplace.text.trim().isEmpty) ||
                      d < 0 || paid < 0 || d > totalItems || paid > totalItems - d + totalFees) {
                    setDialogState(() => errorText = 'Periksa faktur, barang, diskon, dan pembayaran.');
                    return;
                  }
                  Navigator.pop(dialogContext, true);
                },
                child: const Text('Simpan Pembelian'),
              ),
            ],
          );
        },
      ),
    );

    if (saved == true && mounted) {
      try {
        await _purchases.createPurchase(
          invoiceNumber: invoice.text,
          supplierId: purchaseType == 'direct' ? supplierId : null,
          items: items,
          discount: parseCurrencyInput(discount.text),
          purchaseType: purchaseType,
          marketplace: marketplace.text,
          orderNumber: orderNumber.text,
          trackingNumber: trackingNumber.text,
          shippingFee: parseCurrencyInput(shipping.text),
          packingFee: parseCurrencyInput(packing.text),
          insuranceFee: parseCurrencyInput(insurance.text),
          marketplaceFee: parseCurrencyInput(marketplaceFee.text),
          transferFee: parseCurrencyInput(transferFee.text),
          otherFee: parseCurrencyInput(otherFee.text),
          initialPayment: parseCurrencyInput(payment.text),
          paymentMethod: paymentMethod,
          notes: notes.text,
        );
        await _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pembelian tersimpan. Stok bertambah setelah barang diterima.')),
        );
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal menyimpan pembelian: $e')),
        );
      }
    }
    invoice.dispose();
    discount.dispose();
    shipping.dispose();
    packing.dispose();
    insurance.dispose();
    marketplaceFee.dispose();
    transferFee.dispose();
    otherFee.dispose();
    marketplace.dispose();
    orderNumber.dispose();
    trackingNumber.dispose();
    payment.dispose();
    notes.dispose();
    qty.dispose();
    cost.dispose();
    productSearch.dispose();
  }


  Future<void> _receivePurchase(Map<String, Object?> row) async {
    final purchaseId = row['id'] as int;
    final items = await _purchases.getPurchaseItems(purchaseId);
    if (!mounted) return;
    final controllers = <int, TextEditingController>{};
    final sellingPriceControllers = <int, TextEditingController>{};
    final profitPercentControllers = <int, TextEditingController>{};
    final sealedControllers = <int, TextEditingController>{};
    final looseControllers = <int, TextEditingController>{};
    for (final item in items) {
      final id = (item['id'] as num).toInt();
      final ordered = (item['quantity'] as num?)?.toInt() ?? 0;
      final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
      if (ordered > received) {
        controllers[id] = TextEditingController();
        final currentSellingPrice = (item['current_selling_price'] as num?)?.toDouble() ?? 0;
        final hpp = ((item['allocated_unit_cost'] as num?) ??
            (item['unit_cost'] as num?) ?? 0).toDouble();
        sellingPriceControllers[id] = TextEditingController(
          text: formatCurrencyInput(currentSellingPrice),
        );
        profitPercentControllers[id] = TextEditingController(
          text: hpp > 0
              ? _formatPercent(((currentSellingPrice / hpp) - 1) * 100)
              : '',
        );
        if ((item['package_tracking_enabled'] as num?)?.toInt() == 1) {
          sealedControllers[id] = TextEditingController();
          looseControllers[id] = TextEditingController();
        }
      }
    }
    if (controllers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Semua barang pada faktur ini sudah diterima.')),
      );
      return;
    }
    final receiptResult = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text('Terima Barang • ${row['invoice_number']}'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('Isi jumlah yang benar-benar diterima sekarang. Stok hanya bertambah sesuai jumlah ini.'),
                    const SizedBox(height: 10),
                    ...items.where((item) => controllers.containsKey((item['id'] as num).toInt())).map((item) {
                      final id = (item['id'] as num).toInt();
                      final ordered = (item['quantity'] as num?)?.toInt() ?? 0;
                      final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item['product_name']?.toString() ?? '-', style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text('Pesanan $ordered • Sudah diterima $received • Sisa ${ordered - received}',
                              style: const TextStyle(fontSize: 11, color: Colors.grey)),
                            const SizedBox(height: 4),
                            TextField(
                              controller: controllers[id],
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Diterima sekarang', isDense: true, border: OutlineInputBorder()),
                            ),
                            const SizedBox(height: 6),
                            TextField(
                              controller: sellingPriceControllers[id],
                              keyboardType: TextInputType.number,
                              inputFormatters: const [CurrencyInputFormatter()],
                              onChanged: (value) {
                                final hpp = ((item['allocated_unit_cost'] as num?) ??
                                    (item['unit_cost'] as num?) ?? 0).toDouble();
                                if (hpp <= 0) {
                                  profitPercentControllers[id]!.text = '';
                                  return;
                                }
                                if (value.trim().isEmpty) {
                                  profitPercentControllers[id]!.text = '';
                                  return;
                                }
                                final price = parseCurrencyInput(value);
                                profitPercentControllers[id]!.text =
                                    _formatPercent(((price / hpp) - 1) * 100);
                              },
                              decoration: InputDecoration(
                                labelText: 'Harga jual per ${item['base_unit_name'] ?? item['product_unit'] ?? 'satuan'}',
                                isDense: true,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 6),
                            TextField(
                              controller: profitPercentControllers[id],
                              keyboardType: const TextInputType.numberWithOptions(
                                decimal: true,
                                signed: true,
                              ),
                              onChanged: (value) {
                                final hpp = ((item['allocated_unit_cost'] as num?) ??
                                    (item['unit_cost'] as num?) ?? 0).toDouble();
                                final percent = _parsePercent(value);
                                if (hpp <= 0 || percent == null) return;
                                final calculatedPrice =
                                    (hpp * (1 + percent / 100)).round().clamp(0, 1 << 62);
                                sellingPriceControllers[id]!.text =
                                    formatCurrencyInput(calculatedPrice);
                              },
                              decoration: const InputDecoration(
                                labelText: 'Keuntungan (%)',
                                hintText: 'Contoh: 20',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                            if (sealedControllers.containsKey(id)) ...[
                              const SizedBox(height: 6),
                              Text('Rincian fisik: 1 ${item['package_unit_name'] ?? 'kemasan'} = ${item['package_size']} ${item['base_unit_name'] ?? 'satuan'}',
                                style: const TextStyle(fontSize: 11, color: Colors.blueGrey)),
                              const SizedBox(height: 4),
                              TextField(
                                controller: sealedControllers[id],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Jumlah kemasan utuh diterima', isDense: true, border: OutlineInputBorder()),
                              ),
                              const SizedBox(height: 4),
                              TextField(
                                controller: looseControllers[id],
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(labelText: 'Jumlah barang lepas (${item['base_unit_name'] ?? 'satuan dasar'})', isDense: true, border: const OutlineInputBorder()),
                              ),
                            ],
                          ],
                        ),
                      );
                    }),
                    if (error != null)
                      Padding(padding: const EdgeInsets.only(top: 8),
                        child: Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12))),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
              FilledButton(
                onPressed: () {
                  final values = <int, int>{};
                  for (final entry in controllers.entries) {
                    final value = int.tryParse(entry.value.text.trim()) ?? 0;
                    if (value > 0) values[entry.key] = value;
                  }
                  final invalid = values.entries.any((entry) {
                    final item = items.firstWhere((value) => (value['id'] as num).toInt() == entry.key);
                    final ordered = (item['quantity'] as num?)?.toInt() ?? 0;
                    final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
                    return entry.value > ordered - received;
                  });
                  final breakdowns = <int, Map<String, int>>{};
                  var invalidBreakdown = false;
                  for (final entry in values.entries) {
                    if (!sealedControllers.containsKey(entry.key)) continue;
                    final sealed = int.tryParse(sealedControllers[entry.key]!.text.trim());
                    final loose = int.tryParse(looseControllers[entry.key]!.text.trim());
                    final item = items.firstWhere((value) => (value['id'] as num).toInt() == entry.key);
                    final packageSize = (item['package_size'] as num?)?.toInt() ?? 0;
                    if (sealed == null || loose == null || sealed < 0 || loose < 0 ||
                        packageSize <= 0 || sealed * packageSize + loose != entry.value) {
                      invalidBreakdown = true;
                      break;
                    }
                    breakdowns[entry.key] = {'sealedPackages': sealed, 'looseQuantity': loose};
                  }
                  if (values.isEmpty || invalid) {
                    setDialogState(() => error = 'Isi minimal satu jumlah dan jangan melebihi sisa pesanan.');
                    return;
                  }
                  if (invalidBreakdown) {
                    setDialogState(() => error = 'Rincian kemasan utuh dan barang lepas wajib diisi dan jumlahnya harus sama dengan jumlah diterima.');
                    return;
                  }
                  final sellingPrices = <int, int>{};
                  for (final entry in values.entries) {
                    final priceText = sellingPriceControllers[entry.key]!.text.trim();
                    if (priceText.isEmpty) {
                      setDialogState(() => error = 'Harga jual wajib diisi untuk barang yang diterima.');
                      return;
                    }
                    sellingPrices[entry.key] = parseCurrencyInput(priceText);
                  }
                  Navigator.pop(dialogContext, {
                    'quantities': values,
                    'packageBreakdowns': breakdowns,
                    'sellingPrices': sellingPrices,
                  });
                },
                child: const Text('Simpan Penerimaan'),
              ),
            ],
          ),
        );
      },
    );
    for (final controller in controllers.values) {
      controller.dispose();
    }
    for (final controller in sellingPriceControllers.values) {
      controller.dispose();
    }
    for (final controller in profitPercentControllers.values) {
      controller.dispose();
    }
    for (final controller in sealedControllers.values) {
      controller.dispose();
    }
    for (final controller in looseControllers.values) {
      controller.dispose();
    }
    if (receiptResult == null || !mounted) return;
    final quantities = receiptResult['quantities'] as Map<int, int>;
    final packageBreakdowns = receiptResult['packageBreakdowns'] as Map<int, Map<String, int>>;
    final sellingPrices = receiptResult['sellingPrices'] as Map<int, int>;
    try {
      await _purchases.receivePurchaseItems(
        purchaseId: purchaseId,
        receivedQuantities: quantities,
        packageBreakdowns: packageBreakdowns,
        sellingPrices: sellingPrices,
      );
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Penerimaan tersimpan. Stok diperbarui sesuai barang yang diterima.')),
        );
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Penerimaan gagal: $error')),
      );
    }
  }

  Future<void> _cancelPurchase(Map<String, Object?> row) async {
    if (row['status']?.toString() == 'cancelled') return;
    final reasonController = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Batalkan Pembelian'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Faktur: ${row['invoice_number']}'),
            const SizedBox(height: 8),
            const Text(
              'Pembatalan hanya diproses jika belum ada pembayaran, kredit/retur aktif, dan seluruh stok dari faktur masih tersedia. Riwayat faktur tidak dihapus.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: reasonController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Alasan pembatalan *',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Kembali')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              final value = reasonController.text.trim();
              if (value.isNotEmpty) Navigator.pop(dialogContext, value);
            },
            child: const Text('Batalkan Faktur'),
          ),
        ],
      ),
    );
    reasonController.dispose();
    if (reason == null || !mounted) return;
    try {
      await _purchases.cancelPurchase(
        purchaseId: row['id'] as int,
        reason: reason,
      );
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Faktur dibatalkan dan stok telah dikoreksi.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Pembatalan ditolak: $error')),
        );
      }
    }
  }

  Future<void> _showDetails(Map<String, Object?> row) async {
    final id = row['id'] as int;
    final results = await Future.wait([
      _purchases.getPurchaseItems(id),
      _purchases.getPurchasePayments(id),
    ]);
    if (!mounted) return;
    final items = results[0];
    final payments = results[1];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Faktur ${row['invoice_number']}'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (row['purchase_type'] != 'online') Text('Pemasok: ${row['supplier_name'] ?? '-'}'),
                Text('Jenis: ${row['purchase_type'] == 'online' ? 'Online' : 'Langsung'}'),
                if (row['purchase_type'] == 'online') ...[
                  Text('Marketplace: ${row['marketplace'] ?? '-'}'),
                  Text('Nomor pesanan: ${row['order_number'] ?? '-'}'),
                  Text('Resi: ${row['tracking_number'] ?? '-'}'),
                ],
                if (row['status']?.toString() == 'cancelled')
                  Text('DIBATALKAN • ${row['cancel_reason'] ?? '-'}', style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600, fontSize: 11)),
                const SizedBox(height: 8),
                const Text('Barang dibeli', style: TextStyle(fontWeight: FontWeight.w600)),
                ...items.map((item) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: Text('${item['product_name']} × ${item['quantity']}', style: const TextStyle(fontSize: 12))),
                      Text(_money(item['subtotal']), style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                )),
                const Divider(),
                _detailRow('Subtotal', row['subtotal']),
                _detailRow('Diskon', row['discount']),
                _detailRow('Ongkos kirim', row['shipping_fee']),
                _detailRow('Packing', row['packing_fee']),
                _detailRow('Asuransi', row['insurance_fee']),
                _detailRow('Admin marketplace', row['marketplace_fee']),
                _detailRow('Biaya transfer', row['transfer_fee']),
                _detailRow('Biaya lainnya', row['other_fee']),
                _detailRow('Total', row['total']),
                _detailRow('Dibayar', row['paid']),
                _detailRow('Kredit retur', row['return_credit']),
                _detailRow('Sisa utang', ((row['total'] as int? ?? 0) - (row['paid'] as int? ?? 0) - (row['return_credit'] as int? ?? 0)).clamp(0, 1 << 62)),
                const Divider(),
                const Text('Riwayat pembayaran', style: TextStyle(fontWeight: FontWeight.w600)),
                if (payments.isEmpty)
                  const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Text('Belum ada pembayaran.', style: TextStyle(fontSize: 12)))
                else
                  ...payments.map((payment) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Expanded(child: Text(payment['payment_date'] as String? ?? '-', style: const TextStyle(fontSize: 11))),
                        Text(_money(payment['amount']), style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  )),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Tutup')),
          if (row['status']?.toString() != 'cancelled' &&
              items.any((item) => ((item['quantity_received'] as num?)?.toInt() ?? 0) < ((item['quantity'] as num?)?.toInt() ?? 0)))
            FilledButton.tonal(
              onPressed: () {
                Navigator.pop(dialogContext);
                _receivePurchase(row);
              },
              child: const Text('Catat Penerimaan'),
            ),
          if (row['status']?.toString() != 'cancelled')
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _cancelPurchase(row);
              },
              child: const Text('Batalkan', style: TextStyle(color: Colors.red)),
            ),
          if (row['status']?.toString() != 'cancelled' && (row['total'] as int? ?? 0) > (row['paid'] as int? ?? 0) + (row['return_credit'] as int? ?? 0))
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _addPayment(row);
              },
              child: const Text('Bayar Utang'),
            ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, Object? amount) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        Text(_money(amount), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      ],
    ),
  );

  Future<void> _addPayment(Map<String, Object?> row) async {
    final total = row['total'] as int? ?? 0;
    final paid = row['paid'] as int? ?? 0;
    final returnCredit = row['return_credit'] as int? ?? 0;
    final remaining = total - paid - returnCredit;
    final amount = TextEditingController(text: formatCurrencyInput(remaining));
    final value = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Bayar Utang Pemasok'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Faktur: ${row['invoice_number']}'),
            Text('Sisa utang: ${_money(remaining)}'),
            const SizedBox(height: 8),
            TextField(controller: amount, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()],
              decoration: const InputDecoration(labelText: 'Jumlah pembayaran', border: const OutlineInputBorder())),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
          FilledButton(onPressed: () {
            final n = parseCurrencyInput(amount.text);
            if (n > 0 && n <= remaining) Navigator.pop(dialogContext, n);
          }, child: const Text('Simpan')),
        ],
      ),
    );
    if (value != null && mounted) {
      try {
        await _purchases.addPayment(purchaseId: row['id'] as int, amount: value, paymentMethod: 'Tunai');
        await _reload();
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pembayaran gagal: $e')));
      }
    }
    amount.dispose();
  }

  void _openSuppliers() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const SuppliersPage()));
  }

  void _openPurchaseReturns() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const PurchaseReturnsPage()));
  }

  void _openSupplierDebts() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const SupplierDebtsPage()));
  }

  Widget _purchaseMenuTile({
    required String title,
    required IconData icon,
    required List<Color> colors,
    required VoidCallback onTap,
  }) {
    final accent = colors.first;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: accent, size: 25),
              ),
              const SizedBox(height: 7),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pembelian Barang'),
        actions: [
          IconButton(onPressed: _reload, icon: const Icon(Icons.refresh)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createPurchase,
        icon: const Icon(Icons.add_shopping_cart),
        label: const Text('Pembelian'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Menu Pembelian', style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.bold,
                )),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: _purchaseMenuTile(
                      title: 'Pemasok',
                      icon: Icons.local_shipping_outlined,
                      colors: const [Color(0xFF546E7A), Color(0xFF90A4AE)],
                      onTap: _openSuppliers,
                    )),
                    Expanded(child: _purchaseMenuTile(
                      title: 'Retur Beli',
                      icon: Icons.assignment_return_outlined,
                      colors: const [Color(0xFFEF6C00), Color(0xFFFFB74D)],
                      onTap: _openPurchaseReturns,
                    )),
                    Expanded(child: _purchaseMenuTile(
                      title: 'Hutang Pemasok',
                      icon: Icons.account_balance_wallet_outlined,
                      colors: const [Color(0xFFE65100), Color(0xFFFFB74D)],
                      onTap: _openSupplierDebts,
                    )),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextField(
              controller: _search,
              onChanged: (_) => _reload(),
              decoration: InputDecoration(
                hintText: 'Cari faktur, pemasok, atau nama toko',
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<Map<String, Object?>>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) return Center(child: Text('Gagal memuat pembelian: ${snapshot.error}'));
                final rows = snapshot.data ?? [];
                if (rows.isEmpty) return const Center(child: Text('Belum ada transaksi pembelian.'));
                return RefreshIndicator(
                  onRefresh: _reload,
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final total = row['total'] as int? ?? 0;
                      final paid = row['paid'] as int? ?? 0;
                      final returnCredit = row['return_credit'] as int? ?? 0;
                      final remaining = total - paid - returnCredit;
                      final status = row['payment_status'] as String? ?? 'unpaid';
                      final cancelled = row['status']?.toString() == 'cancelled';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          onTap: () => _showDetails(row),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          leading: CircleAvatar(
                            radius: 19,
                            backgroundColor: const Color(0xFFE8EEFF),
                            child: const Icon(Icons.inventory_2_outlined, color: Color(0xFF3157B7), size: 20),
                          ),
                          title: Text(row['invoice_number'] as String? ?? '-', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text('${row['purchase_type'] == 'online' ? 'Online • ${row['marketplace'] ?? 'Toko online'}' : 'Langsung • ${row['supplier_name'] ?? 'Pemasok'}'} • Barang: ${row['receiving_status'] == 'received' ? 'Diterima' : row['receiving_status'] == 'partial' ? 'Sebagian' : 'Belum diterima'} • Dibayar ${_money(paid)} • Sisa ${_money(remaining)}',
                              maxLines: 2, style: const TextStyle(fontSize: 11)),
                          ),
                          trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(_money(total), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              Text(cancelled ? 'Dibatalkan' : status == 'paid' ? 'Lunas' : status == 'partial' ? 'Sebagian' : 'Belum lunas',
                                style: TextStyle(fontSize: 10, color: cancelled ? Colors.red : status == 'paid' ? Colors.green : Colors.orange)),
                              if (!cancelled && remaining > 0)
                                InkWell(onTap: () => _addPayment(row),
                                  child: const Text('Bayar', style: TextStyle(fontSize: 11, color: Color(0xFF3157B7), fontWeight: FontWeight.w600))),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
), '');
  }

  double? _parsePercent(String value) {
    return double.tryParse(value.trim().replaceAll(',', '.'));
  }

  String _money(Object? value) {
    final amount = value is num ? value.toInt() : 0;
    final digits = amount.toString();
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
      out.write(digits[i]);
    }
    return 'Rp$out';
  }

  Future<void> _reload() async {
    final next = _purchases.getPurchases(keyword: _search.text);
    setState(() => _future = next);
    await next;
  }

  Future<void> _createPurchase() async {
    final suppliers = await _suppliers.getSuppliers();
    var products = await _products.getProducts();
    if (!mounted) return;
    final invoice = TextEditingController(text: 'PB-${DateTime.now().millisecondsSinceEpoch}');
    final discount = TextEditingController(text: '0');
    final shipping = TextEditingController(text: '0');
    final packing = TextEditingController(text: '0');
    final insurance = TextEditingController(text: '0');
    final marketplaceFee = TextEditingController(text: '0');
    final transferFee = TextEditingController(text: '0');
    final otherFee = TextEditingController(text: '0');
    final marketplace = TextEditingController();
    final orderNumber = TextEditingController();
    final trackingNumber = TextEditingController();
    final payment = TextEditingController(text: '0');
    final notes = TextEditingController();
    int? supplierId = suppliers.isEmpty ? null : suppliers.first['id'] as int;
    int? productId;
    var variants = <Map<String, Object?>>[];
    int? variantId;
    final productSearch = TextEditingController();
    final qty = TextEditingController(text: '1');
    final cost = TextEditingController(text: '0');
    String purchaseQuantityMode = 'base';
    final items = <Map<String, Object?>>[];
    String purchaseType = 'direct';
    String paymentMethod = 'Tunai';
    String? errorText;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final totalItems = items.fold<int>(0, (sum, item) => sum + (item['subtotal'] as int));
          final totalFees = [shipping, packing, insurance, marketplaceFee, transferFee, otherFee]
              .fold<int>(0, (sum, controller) => sum + parseCurrencyInput(controller.text));
          final grandTotal = totalItems - parseCurrencyInput(discount.text) + totalFees;
          final selectedForQuantity = products.where((p) => p['id'] == productId).toList();
          final selectedProduct = selectedForQuantity.isEmpty ? null : selectedForQuantity.first;
          // Package ledger is tracked at the parent-product level, not per variant.
          final packageTracked = (selectedProduct?['package_tracking_enabled'] as num?)?.toInt() == 1 && (variantId == null || variantId == -1);
          final packageSize = (selectedProduct?['package_size'] as num?)?.toInt() ?? 0;
          final packageName = selectedProduct?['package_unit_name']?.toString() ?? 'kemasan';
          final baseUnitName = selectedProduct?['base_unit_name']?.toString() ?? selectedProduct?['unit']?.toString() ?? 'pcs';
          return AlertDialog(
            title: const Text('Pembelian Baru'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: purchaseType,
                      decoration: const InputDecoration(labelText: 'Jenis pembelian', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'direct', child: Text('Pembelian langsung')),
                        DropdownMenuItem(value: 'online', child: Text('Pembelian online')),
                      ],
                      onChanged: (value) => setDialogState(() => purchaseType = value ?? 'direct'),
                    ),
                    const SizedBox(height: 8),
                    if (purchaseType == 'online') ...[
                      TextField(controller: marketplace, decoration: const InputDecoration(labelText: 'Marketplace / nama toko online *', border: OutlineInputBorder())),
                      const SizedBox(height: 8),
                      TextField(controller: orderNumber, decoration: const InputDecoration(labelText: 'Nomor pesanan', border: OutlineInputBorder())),
                      const SizedBox(height: 8),
                      TextField(controller: trackingNumber, decoration: const InputDecoration(labelText: 'Nomor resi / tracking', border: OutlineInputBorder())),
                      const SizedBox(height: 8),
                    ],
                    TextField(controller: invoice, decoration: const InputDecoration(labelText: 'Nomor faktur *', border: const OutlineInputBorder())),
                    const SizedBox(height: 8),
                    if (purchaseType == 'direct') ...[
                      if (suppliers.isNotEmpty)
                        DropdownButtonFormField<int>(
                          initialValue: supplierId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Pemasok *', border: OutlineInputBorder()),
                          items: suppliers.map((s) => DropdownMenuItem<int>(
                            value: s['id'] as int,
                            child: Text(s['name'] as String? ?? '-'),
                          )).toList(),
                          onChanged: (v) => setDialogState(() => supplierId = v),
                        )
                      else
                        const Text('Tambahkan data pemasok untuk pembelian langsung.',
                          style: TextStyle(fontSize: 12, color: Colors.orange)),
                      const SizedBox(height: 8),
                    ],
                    const Text('Tambah barang', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    TextField(
                      controller: productSearch,
                      decoration: const InputDecoration(
                        labelText: 'Cari produk (nama / SKU / barcode)',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 6),
                    if (productSearch.text.trim().isNotEmpty)
                      ...products.where((p) {
                        final q = productSearch.text.trim().toLowerCase();
                        return ['name', 'sku', 'barcode', 'category', 'brand']
                            .any((key) => (p[key]?.toString().toLowerCase() ?? '').contains(q));
                      }).take(8).map((p) => ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.inventory_2_outlined),
                        title: Text(p['name']?.toString() ?? '-'),
                        subtitle: Text([
                          if ((p['sku']?.toString() ?? '').isNotEmpty) 'SKU ${p['sku']}',
                          if ((p['barcode']?.toString() ?? '').isNotEmpty) 'Barcode ${p['barcode']}',
                          'Stok ${p['stock'] ?? 0}',
                        ].join(' • ')),
                        selected: productId == p['id'],
                        onTap: () async {
                          final selectedId = p['id'] as int;
                          final nextVariants = await _products.getProductVariants(selectedId);
                          if (!context.mounted) return;
                          setDialogState(() {
                            productId = selectedId;
                            purchaseQuantityMode = 'base';
                            qty.text = '1';
                            variants = nextVariants.where((item) => (item['is_active'] as int? ?? 1) == 1).toList();
                            variantId = variants.isEmpty ? null : variants.first['id'] as int;
                            final selectedVariant = variants.isEmpty ? null : variants.first;
                            cost.text = formatCurrencyInput(selectedVariant?['purchase_price'] ?? p['purchase_price'] ?? 0);
                          });
                        },
                      )),
                    if (productSearch.text.trim().isEmpty)
                      const Text('Ketik nama, SKU, atau barcode untuk mencari barang.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    if (productSearch.text.trim().isNotEmpty &&
                        !products.any((p) => ['name', 'sku', 'barcode', 'category', 'brand']
                            .any((key) => (p[key]?.toString().toLowerCase() ?? '').contains(productSearch.text.trim().toLowerCase()))))
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('Produk belum ditemukan. Buat data produk baru untuk barang ini.', style: TextStyle(fontSize: 12, color: Colors.orange)),
                      ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final name = TextEditingController(text: productSearch.text.trim());
                        final sku = TextEditingController();
                        final barcode = TextEditingController();
                        final category = TextEditingController();
                        final brand = TextEditingController();
                        final unit = TextEditingController(text: 'pcs');
                        final purchasePrice = TextEditingController(text: cost.text);
                        try {
                          final created = await showDialog<bool>(
                            context: context,
                            builder: (createContext) => AlertDialog(
                              title: const Text('Buat Produk Baru'),
                              content: SizedBox(
                                width: 440,
                                child: SingleChildScrollView(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Nama produk *', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: sku, decoration: const InputDecoration(labelText: 'SKU (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: barcode, decoration: const InputDecoration(labelText: 'Barcode (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: category, decoration: const InputDecoration(labelText: 'Kategori (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: brand, decoration: const InputDecoration(labelText: 'Merek (opsional)', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: unit, decoration: const InputDecoration(labelText: 'Satuan', border: OutlineInputBorder())),
                                      const SizedBox(height: 8),
                                      TextField(controller: purchasePrice, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Harga beli satuan', border: OutlineInputBorder())),
                                      const SizedBox(height: 6),
                                      const Text('Stok awal otomatis 0. Stok baru bertambah saat penerimaan pembelian.', style: TextStyle(fontSize: 11, color: Colors.grey)),
                                    ],
                                  ),
                                ),
                              ),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(createContext, false), child: const Text('Batal')),
                                FilledButton(
                                  onPressed: () => Navigator.pop(createContext, name.text.trim().isNotEmpty),
                                  child: const Text('Buat Produk'),
                                ),
                              ],
                            ),
                          );
                          if (created != true || !context.mounted) return;
                          final normalizedName = name.text.trim().toLowerCase();
                          final normalizedSku = sku.text.trim().toLowerCase();
                          final normalizedBarcode = barcode.text.trim().toLowerCase();
                          final duplicate = products.where((product) {
                            final existingName = (product['name']?.toString() ?? '').trim().toLowerCase();
                            final existingSku = (product['sku']?.toString() ?? '').trim().toLowerCase();
                            final existingBarcode = (product['barcode']?.toString() ?? '').trim().toLowerCase();
                            return existingName == normalizedName ||
                                (normalizedSku.isNotEmpty && existingSku == normalizedSku) ||
                                (normalizedBarcode.isNotEmpty && existingBarcode == normalizedBarcode);
                          }).toList();
                          if (duplicate.isNotEmpty) {
                            final existingName = duplicate.first['name']?.toString() ?? 'Produk yang sudah ada';
                            setDialogState(() => errorText =
                                'Produk "$existingName" sudah terdaftar. Cari dan pilih produk tersebut agar stok tidak terpecah.');
                            return;
                          }
                          final newId = await _products.addProduct(
                            name: name.text.trim(),
                            sku: sku.text,
                            barcode: barcode.text,
                            category: category.text,
                            brand: brand.text,
                            unit: unit.text,
                            purchasePrice: parseCurrencyInput(purchasePrice.text),
                            sellingPrice: 0,
                            initialStock: 0,
                            minimumStock: 0,
                            trackStock: true,
                          );
                          final refreshed = await _products.getProducts();
                          final newProduct = refreshed.firstWhere((p) => p['id'] == newId);
                          final newVariants = await _products.getProductVariants(newId);
                          if (!context.mounted) return;
                          setDialogState(() {
                            products = refreshed;
                            productId = newId;
                            purchaseQuantityMode = 'base';
                            qty.text = '1';
                            variants = newVariants.where((item) => (item['is_active'] as int? ?? 1) == 1).toList();
                            variantId = variants.isEmpty ? null : variants.first['id'] as int;
                            productSearch.text = newProduct['name']?.toString() ?? name.text.trim();
                            cost.text = formatCurrencyInput(purchasePrice.text.isEmpty ? 0 : parseCurrencyInput(purchasePrice.text));
                            errorText = null;
                          });
                        } catch (error) {
                          if (context.mounted) setDialogState(() => errorText = 'Gagal membuat produk: $error');
                        } finally {
                          for (final controller in [name, sku, barcode, category, brand, unit, purchasePrice]) {
                            controller.dispose();
                          }
                        }
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Buat Produk Baru'),
                    ),
                    if (variants.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        initialValue: variantId,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Varian produk', border: const OutlineInputBorder()),
                        items: [
                          const DropdownMenuItem<int>(
                            value: -1,
                            child: Text('Produk utama', overflow: TextOverflow.ellipsis),
                          ),
                          ...variants.map((v) => DropdownMenuItem<int>(
                            value: v['id'] as int,
                            child: Text(v['name']?.toString() ?? '-', overflow: TextOverflow.ellipsis),
                          )),
                        ],
                        onChanged: (v) {
                          setDialogState(() {
                            variantId = v;
                            // Parent stock may use package tracking; variants always use base units.
                            purchaseQuantityMode = 'base';
                            qty.text = '1';
                            final selected = v == -1
                                ? null
                                : variants.firstWhere((item) => item['id'] == v);
                            cost.text = formatCurrencyInput(
                              selected?['purchase_price'] ?? selectedProduct?['purchase_price'] ?? 0,
                            );
                          });
                        },
                      ),
                    ],
                    const SizedBox(height: 8),
                    if (packageTracked && packageSize > 0) ...[
                      DropdownButtonFormField<String>(
                        initialValue: purchaseQuantityMode,
                        decoration: const InputDecoration(labelText: 'Satuan jumlah pembelian', border: OutlineInputBorder()),
                        items: [
                          DropdownMenuItem(value: 'base', child: Text('Ecer / $baseUnitName')),
                          DropdownMenuItem(value: 'package', child: Text('$packageName (isi $packageSize $baseUnitName)')),
                        ],
                        onChanged: (value) => setDialogState(() => purchaseQuantityMode = value ?? 'base'),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        purchaseQuantityMode == 'package'
                          ? 'Jumlah yang dimasukkan adalah jumlah $packageName. Stok akan dikonversi menjadi $baseUnitName.'
                          : 'Jumlah yang dimasukkan adalah jumlah satuan ecer ($baseUnitName).',
                        style: const TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                    ],
                    Row(
                      children: [
                        Expanded(child: TextField(controller: qty, keyboardType: TextInputType.number,
                          decoration: InputDecoration(labelText: packageTracked && purchaseQuantityMode == 'package' ? 'Jumlah $packageName' : 'Jumlah ${packageTracked ? baseUnitName : ''}'.trim(), border: const OutlineInputBorder()))),
                        const SizedBox(width: 8),
                        Expanded(child: TextField(controller: cost, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()],
                          decoration: InputDecoration(labelText: packageTracked ? 'Harga beli per $baseUnitName' : 'Harga beli', border: const OutlineInputBorder()))),
                        IconButton(
                          tooltip: 'Tambahkan barang',
                          onPressed: () {
                            final selectedProducts = products.where((p) => p['id'] == productId).toList();
                            if (selectedProducts.isEmpty) {
                              setDialogState(() => errorText = 'Cari lalu pilih produk terlebih dahulu.');
                              return;
                            }
                            final product = selectedProducts.first;
                            final matches = variants.where((v) => v['id'] == variantId).toList();
                            final selectedVariant = matches.isEmpty ? null : matches.first;
                            final enteredQuantity = int.tryParse(qty.text) ?? 0;
                            final trackedSize = (product['package_tracking_enabled'] as num?)?.toInt() == 1
                                ? (product['package_size'] as num?)?.toInt() ?? 0 : 0;
                            final q = purchaseQuantityToBaseUnits(
                              enteredQuantity: enteredQuantity,
                              packageMode: purchaseQuantityMode == 'package',
                              packageSize: trackedSize,
                            );
                            final price = cost.text.trim().isEmpty ? -1 : parseCurrencyInput(cost.text);
                            if (enteredQuantity <= 0 || q <= 0 || price < 0 || (purchaseQuantityMode == 'package' && trackedSize <= 0) || (variants.isNotEmpty && selectedVariant == null && variantId != -1)) {
                              setDialogState(() => errorText = 'Pilih varian, jumlah, dan harga beli yang valid.');
                              return;
                            }
                            final selectedVariantId = variantId == -1 ? null : variantId;
                            final displayName = selectedVariant == null
                                ? product['name'] as String
                                : '${product['name']} - ${selectedVariant['name']}';
                            // Keep separate purchase lines when their unit costs differ.
                            // Merging them would overwrite the earlier line's HPP.
                            final existing = items.indexWhere((i) =>
                                i['product_id'] == productId &&
                                i['variant_id'] == selectedVariantId &&
                                i['unit_cost'] == price);
                            if (existing >= 0) {
                              final old = items[existing];
                              final nextQty = (old['quantity'] as int) + q;
                              old['quantity'] = nextQty;
                              old['base_unit_name'] = packageTracked ? baseUnitName : (product['unit']?.toString() ?? '');
                              old['unit_cost'] = price;
                              old['subtotal'] = nextQty * price;
                            } else {
                              items.add({
                                'product_id': productId,
                                'variant_id': selectedVariantId,
                                'product_name': displayName,
                                'quantity': q,
                                'base_unit_name': packageTracked ? baseUnitName : (product['unit']?.toString() ?? ''),
                                'unit_cost': price,
                                'discount': 0,
                                'subtotal': q * price,
                              });
                            }
                            errorText = null;
                            setDialogState(() {});
                          },
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                      ],
                    ),
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...items.asMap().entries.map((entry) {
                        final item = entry.value;
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(item['product_name'] as String, style: const TextStyle(fontSize: 13)),
                          subtitle: Text('${item['quantity']} ${item['base_unit_name'] ?? ''} × ${_money(item['unit_cost'])} per satuan'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_money(item['subtotal'])),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: () => setDialogState(() => items.removeAt(entry.key)),
                                icon: const Icon(Icons.close, size: 18),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                    const Divider(),
                    const Text('Biaya tambahan pembelian', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    for (final entry in <MapEntry<String, TextEditingController>>[
                      MapEntry('Ongkos kirim', shipping),
                      MapEntry('Packing', packing),
                      MapEntry('Asuransi', insurance),
                      MapEntry('Admin marketplace', marketplaceFee),
                      MapEntry('Biaya transfer', transferFee),
                      MapEntry('Biaya lainnya', otherFee),
                    ]) ...[
                      TextField(controller: entry.value, keyboardType: TextInputType.number,
                        onChanged: (_) => setDialogState(() {}),
                        inputFormatters: const [CurrencyInputFormatter()],
                        decoration: InputDecoration(labelText: entry.key, border: const OutlineInputBorder(), isDense: true)),
                      const SizedBox(height: 6),
                    ],
                    TextField(controller: discount, keyboardType: TextInputType.number, onChanged: (_) => setDialogState(() {}), inputFormatters: const [CurrencyInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Diskon pembelian', border: const OutlineInputBorder())),
                    const SizedBox(height: 8),
                    Text('Total termasuk biaya tambahan: ${_money(grandTotal)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: paymentMethod,
                      decoration: const InputDecoration(labelText: 'Metode pembayaran', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'Tunai', child: Text('Tunai')),
                        DropdownMenuItem(value: 'Transfer Bank', child: Text('Transfer Bank')),
                      ],
                      onChanged: (value) => setDialogState(() => paymentMethod = value ?? 'Tunai'),
                    ),
                    const SizedBox(height: 8),
                    TextField(controller: payment, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()],
                      decoration: const InputDecoration(labelText: 'Pembayaran awal', border: const OutlineInputBorder())),
                    const SizedBox(height: 8),
                    TextField(controller: notes, maxLines: 2,
                      decoration: const InputDecoration(labelText: 'Catatan', border: const OutlineInputBorder())),
                    if (errorText != null)
                      Padding(padding: const EdgeInsets.only(top: 8),
                        child: Text(errorText!, style: const TextStyle(color: Colors.red, fontSize: 12))),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
              FilledButton(
                onPressed: () {
                  final d = discount.text.trim().isEmpty ? -1 : parseCurrencyInput(discount.text);
                  final paid = payment.text.trim().isEmpty ? -1 : parseCurrencyInput(payment.text);
                  if (invoice.text.trim().isEmpty || items.isEmpty ||
                      (purchaseType == 'direct' && supplierId == null) ||
                      (purchaseType == 'online' && marketplace.text.trim().isEmpty) ||
                      d < 0 || paid < 0 || d > totalItems || paid > totalItems - d + totalFees) {
                    setDialogState(() => errorText = 'Periksa faktur, barang, diskon, dan pembayaran.');
                    return;
                  }
                  Navigator.pop(dialogContext, true);
                },
                child: const Text('Simpan Pembelian'),
              ),
            ],
          );
        },
      ),
    );

    if (saved == true && mounted) {
      try {
        await _purchases.createPurchase(
          invoiceNumber: invoice.text,
          supplierId: purchaseType == 'direct' ? supplierId : null,
          items: items,
          discount: parseCurrencyInput(discount.text),
          purchaseType: purchaseType,
          marketplace: marketplace.text,
          orderNumber: orderNumber.text,
          trackingNumber: trackingNumber.text,
          shippingFee: parseCurrencyInput(shipping.text),
          packingFee: parseCurrencyInput(packing.text),
          insuranceFee: parseCurrencyInput(insurance.text),
          marketplaceFee: parseCurrencyInput(marketplaceFee.text),
          transferFee: parseCurrencyInput(transferFee.text),
          otherFee: parseCurrencyInput(otherFee.text),
          initialPayment: parseCurrencyInput(payment.text),
          paymentMethod: paymentMethod,
          notes: notes.text,
        );
        await _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pembelian tersimpan. Stok bertambah setelah barang diterima.')),
        );
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal menyimpan pembelian: $e')),
        );
      }
    }
    invoice.dispose();
    discount.dispose();
    shipping.dispose();
    packing.dispose();
    insurance.dispose();
    marketplaceFee.dispose();
    transferFee.dispose();
    otherFee.dispose();
    marketplace.dispose();
    orderNumber.dispose();
    trackingNumber.dispose();
    payment.dispose();
    notes.dispose();
    qty.dispose();
    cost.dispose();
    productSearch.dispose();
  }


  Future<void> _receivePurchase(Map<String, Object?> row) async {
    final purchaseId = row['id'] as int;
    final items = await _purchases.getPurchaseItems(purchaseId);
    if (!mounted) return;
    final controllers = <int, TextEditingController>{};
    final sellingPriceControllers = <int, TextEditingController>{};
    final profitPercentControllers = <int, TextEditingController>{};
    final sealedControllers = <int, TextEditingController>{};
    final looseControllers = <int, TextEditingController>{};
    for (final item in items) {
      final id = (item['id'] as num).toInt();
      final ordered = (item['quantity'] as num?)?.toInt() ?? 0;
      final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
      if (ordered > received) {
        controllers[id] = TextEditingController();
        final currentSellingPrice = (item['current_selling_price'] as num?)?.toDouble() ?? 0;
        final hpp = ((item['allocated_unit_cost'] as num?) ??
            (item['unit_cost'] as num?) ?? 0).toDouble();
        sellingPriceControllers[id] = TextEditingController(
          text: formatCurrencyInput(currentSellingPrice),
        );
        profitPercentControllers[id] = TextEditingController(
          text: hpp > 0
              ? _formatPercent(((currentSellingPrice / hpp) - 1) * 100)
              : '',
        );
        if ((item['package_tracking_enabled'] as num?)?.toInt() == 1) {
          sealedControllers[id] = TextEditingController();
          looseControllers[id] = TextEditingController();
        }
      }
    }
    if (controllers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Semua barang pada faktur ini sudah diterima.')),
      );
      return;
    }
    final receiptResult = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text('Terima Barang • ${row['invoice_number']}'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('Isi jumlah yang benar-benar diterima sekarang. Stok hanya bertambah sesuai jumlah ini.'),
                    const SizedBox(height: 10),
                    ...items.where((item) => controllers.containsKey((item['id'] as num).toInt())).map((item) {
                      final id = (item['id'] as num).toInt();
                      final ordered = (item['quantity'] as num?)?.toInt() ?? 0;
                      final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item['product_name']?.toString() ?? '-', style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text('Pesanan $ordered • Sudah diterima $received • Sisa ${ordered - received}',
                              style: const TextStyle(fontSize: 11, color: Colors.grey)),
                            const SizedBox(height: 4),
                            TextField(
                              controller: controllers[id],
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Diterima sekarang', isDense: true, border: OutlineInputBorder()),
                            ),
                            const SizedBox(height: 6),
                            TextField(
                              controller: sellingPriceControllers[id],
                              keyboardType: TextInputType.number,
                              inputFormatters: const [CurrencyInputFormatter()],
                              onChanged: (value) {
                                final hpp = ((item['allocated_unit_cost'] as num?) ??
                                    (item['unit_cost'] as num?) ?? 0).toDouble();
                                if (hpp <= 0) {
                                  profitPercentControllers[id]!.text = '';
                                  return;
                                }
                                if (value.trim().isEmpty) {
                                  profitPercentControllers[id]!.text = '';
                                  return;
                                }
                                final price = parseCurrencyInput(value);
                                profitPercentControllers[id]!.text =
                                    _formatPercent(((price / hpp) - 1) * 100);
                              },
                              decoration: InputDecoration(
                                labelText: 'Harga jual per ${item['base_unit_name'] ?? item['product_unit'] ?? 'satuan'}',
                                isDense: true,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 6),
                            TextField(
                              controller: profitPercentControllers[id],
                              keyboardType: const TextInputType.numberWithOptions(
                                decimal: true,
                                signed: true,
                              ),
                              onChanged: (value) {
                                final hpp = ((item['allocated_unit_cost'] as num?) ??
                                    (item['unit_cost'] as num?) ?? 0).toDouble();
                                final percent = _parsePercent(value);
                                if (hpp <= 0 || percent == null) return;
                                final calculatedPrice =
                                    (hpp * (1 + percent / 100)).round().clamp(0, 1 << 62);
                                sellingPriceControllers[id]!.text =
                                    formatCurrencyInput(calculatedPrice);
                              },
                              decoration: const InputDecoration(
                                labelText: 'Keuntungan (%)',
                                hintText: 'Contoh: 20',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                            if (sealedControllers.containsKey(id)) ...[
                              const SizedBox(height: 6),
                              Text('Rincian fisik: 1 ${item['package_unit_name'] ?? 'kemasan'} = ${item['package_size']} ${item['base_unit_name'] ?? 'satuan'}',
                                style: const TextStyle(fontSize: 11, color: Colors.blueGrey)),
                              const SizedBox(height: 4),
                              TextField(
                                controller: sealedControllers[id],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Jumlah kemasan utuh diterima', isDense: true, border: OutlineInputBorder()),
                              ),
                              const SizedBox(height: 4),
                              TextField(
                                controller: looseControllers[id],
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(labelText: 'Jumlah barang lepas (${item['base_unit_name'] ?? 'satuan dasar'})', isDense: true, border: const OutlineInputBorder()),
                              ),
                            ],
                          ],
                        ),
                      );
                    }),
                    if (error != null)
                      Padding(padding: const EdgeInsets.only(top: 8),
                        child: Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12))),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
              FilledButton(
                onPressed: () {
                  final values = <int, int>{};
                  for (final entry in controllers.entries) {
                    final value = int.tryParse(entry.value.text.trim()) ?? 0;
                    if (value > 0) values[entry.key] = value;
                  }
                  final invalid = values.entries.any((entry) {
                    final item = items.firstWhere((value) => (value['id'] as num).toInt() == entry.key);
                    final ordered = (item['quantity'] as num?)?.toInt() ?? 0;
                    final received = (item['quantity_received'] as num?)?.toInt() ?? 0;
                    return entry.value > ordered - received;
                  });
                  final breakdowns = <int, Map<String, int>>{};
                  var invalidBreakdown = false;
                  for (final entry in values.entries) {
                    if (!sealedControllers.containsKey(entry.key)) continue;
                    final sealed = int.tryParse(sealedControllers[entry.key]!.text.trim());
                    final loose = int.tryParse(looseControllers[entry.key]!.text.trim());
                    final item = items.firstWhere((value) => (value['id'] as num).toInt() == entry.key);
                    final packageSize = (item['package_size'] as num?)?.toInt() ?? 0;
                    if (sealed == null || loose == null || sealed < 0 || loose < 0 ||
                        packageSize <= 0 || sealed * packageSize + loose != entry.value) {
                      invalidBreakdown = true;
                      break;
                    }
                    breakdowns[entry.key] = {'sealedPackages': sealed, 'looseQuantity': loose};
                  }
                  if (values.isEmpty || invalid) {
                    setDialogState(() => error = 'Isi minimal satu jumlah dan jangan melebihi sisa pesanan.');
                    return;
                  }
                  if (invalidBreakdown) {
                    setDialogState(() => error = 'Rincian kemasan utuh dan barang lepas wajib diisi dan jumlahnya harus sama dengan jumlah diterima.');
                    return;
                  }
                  final sellingPrices = <int, int>{};
                  for (final entry in values.entries) {
                    final priceText = sellingPriceControllers[entry.key]!.text.trim();
                    if (priceText.isEmpty) {
                      setDialogState(() => error = 'Harga jual wajib diisi untuk barang yang diterima.');
                      return;
                    }
                    sellingPrices[entry.key] = parseCurrencyInput(priceText);
                  }
                  Navigator.pop(dialogContext, {
                    'quantities': values,
                    'packageBreakdowns': breakdowns,
                    'sellingPrices': sellingPrices,
                  });
                },
                child: const Text('Simpan Penerimaan'),
              ),
            ],
          ),
        );
      },
    );
    for (final controller in controllers.values) {
      controller.dispose();
    }
    for (final controller in sellingPriceControllers.values) {
      controller.dispose();
    }
    for (final controller in profitPercentControllers.values) {
      controller.dispose();
    }
    for (final controller in sealedControllers.values) {
      controller.dispose();
    }
    for (final controller in looseControllers.values) {
      controller.dispose();
    }
    if (receiptResult == null || !mounted) return;
    final quantities = receiptResult['quantities'] as Map<int, int>;
    final packageBreakdowns = receiptResult['packageBreakdowns'] as Map<int, Map<String, int>>;
    final sellingPrices = receiptResult['sellingPrices'] as Map<int, int>;
    try {
      await _purchases.receivePurchaseItems(
        purchaseId: purchaseId,
        receivedQuantities: quantities,
        packageBreakdowns: packageBreakdowns,
        sellingPrices: sellingPrices,
      );
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Penerimaan tersimpan. Stok diperbarui sesuai barang yang diterima.')),
        );
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Penerimaan gagal: $error')),
      );
    }
  }

  Future<void> _cancelPurchase(Map<String, Object?> row) async {
    if (row['status']?.toString() == 'cancelled') return;
    final reasonController = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Batalkan Pembelian'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Faktur: ${row['invoice_number']}'),
            const SizedBox(height: 8),
            const Text(
              'Pembatalan hanya diproses jika belum ada pembayaran, kredit/retur aktif, dan seluruh stok dari faktur masih tersedia. Riwayat faktur tidak dihapus.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: reasonController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Alasan pembatalan *',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Kembali')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              final value = reasonController.text.trim();
              if (value.isNotEmpty) Navigator.pop(dialogContext, value);
            },
            child: const Text('Batalkan Faktur'),
          ),
        ],
      ),
    );
    reasonController.dispose();
    if (reason == null || !mounted) return;
    try {
      await _purchases.cancelPurchase(
        purchaseId: row['id'] as int,
        reason: reason,
      );
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Faktur dibatalkan dan stok telah dikoreksi.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Pembatalan ditolak: $error')),
        );
      }
    }
  }

  Future<void> _showDetails(Map<String, Object?> row) async {
    final id = row['id'] as int;
    final results = await Future.wait([
      _purchases.getPurchaseItems(id),
      _purchases.getPurchasePayments(id),
    ]);
    if (!mounted) return;
    final items = results[0];
    final payments = results[1];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Faktur ${row['invoice_number']}'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (row['purchase_type'] != 'online') Text('Pemasok: ${row['supplier_name'] ?? '-'}'),
                Text('Jenis: ${row['purchase_type'] == 'online' ? 'Online' : 'Langsung'}'),
                if (row['purchase_type'] == 'online') ...[
                  Text('Marketplace: ${row['marketplace'] ?? '-'}'),
                  Text('Nomor pesanan: ${row['order_number'] ?? '-'}'),
                  Text('Resi: ${row['tracking_number'] ?? '-'}'),
                ],
                if (row['status']?.toString() == 'cancelled')
                  Text('DIBATALKAN • ${row['cancel_reason'] ?? '-'}', style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600, fontSize: 11)),
                const SizedBox(height: 8),
                const Text('Barang dibeli', style: TextStyle(fontWeight: FontWeight.w600)),
                ...items.map((item) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: Text('${item['product_name']} × ${item['quantity']}', style: const TextStyle(fontSize: 12))),
                      Text(_money(item['subtotal']), style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                )),
                const Divider(),
                _detailRow('Subtotal', row['subtotal']),
                _detailRow('Diskon', row['discount']),
                _detailRow('Ongkos kirim', row['shipping_fee']),
                _detailRow('Packing', row['packing_fee']),
                _detailRow('Asuransi', row['insurance_fee']),
                _detailRow('Admin marketplace', row['marketplace_fee']),
                _detailRow('Biaya transfer', row['transfer_fee']),
                _detailRow('Biaya lainnya', row['other_fee']),
                _detailRow('Total', row['total']),
                _detailRow('Dibayar', row['paid']),
                _detailRow('Kredit retur', row['return_credit']),
                _detailRow('Sisa utang', ((row['total'] as int? ?? 0) - (row['paid'] as int? ?? 0) - (row['return_credit'] as int? ?? 0)).clamp(0, 1 << 62)),
                const Divider(),
                const Text('Riwayat pembayaran', style: TextStyle(fontWeight: FontWeight.w600)),
                if (payments.isEmpty)
                  const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Text('Belum ada pembayaran.', style: TextStyle(fontSize: 12)))
                else
                  ...payments.map((payment) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Expanded(child: Text(payment['payment_date'] as String? ?? '-', style: const TextStyle(fontSize: 11))),
                        Text(_money(payment['amount']), style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  )),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Tutup')),
          if (row['status']?.toString() != 'cancelled' &&
              items.any((item) => ((item['quantity_received'] as num?)?.toInt() ?? 0) < ((item['quantity'] as num?)?.toInt() ?? 0)))
            FilledButton.tonal(
              onPressed: () {
                Navigator.pop(dialogContext);
                _receivePurchase(row);
              },
              child: const Text('Catat Penerimaan'),
            ),
          if (row['status']?.toString() != 'cancelled')
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _cancelPurchase(row);
              },
              child: const Text('Batalkan', style: TextStyle(color: Colors.red)),
            ),
          if (row['status']?.toString() != 'cancelled' && (row['total'] as int? ?? 0) > (row['paid'] as int? ?? 0) + (row['return_credit'] as int? ?? 0))
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _addPayment(row);
              },
              child: const Text('Bayar Utang'),
            ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, Object? amount) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        Text(_money(amount), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      ],
    ),
  );

  Future<void> _addPayment(Map<String, Object?> row) async {
    final total = row['total'] as int? ?? 0;
    final paid = row['paid'] as int? ?? 0;
    final returnCredit = row['return_credit'] as int? ?? 0;
    final remaining = total - paid - returnCredit;
    final amount = TextEditingController(text: formatCurrencyInput(remaining));
    final value = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Bayar Utang Pemasok'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Faktur: ${row['invoice_number']}'),
            Text('Sisa utang: ${_money(remaining)}'),
            const SizedBox(height: 8),
            TextField(controller: amount, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()],
              decoration: const InputDecoration(labelText: 'Jumlah pembayaran', border: const OutlineInputBorder())),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
          FilledButton(onPressed: () {
            final n = parseCurrencyInput(amount.text);
            if (n > 0 && n <= remaining) Navigator.pop(dialogContext, n);
          }, child: const Text('Simpan')),
        ],
      ),
    );
    if (value != null && mounted) {
      try {
        await _purchases.addPayment(purchaseId: row['id'] as int, amount: value, paymentMethod: 'Tunai');
        await _reload();
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pembayaran gagal: $e')));
      }
    }
    amount.dispose();
  }

  void _openSuppliers() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const SuppliersPage()));
  }

  void _openPurchaseReturns() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const PurchaseReturnsPage()));
  }

  void _openSupplierDebts() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const SupplierDebtsPage()));
  }

  Widget _purchaseMenuTile({
    required String title,
    required IconData icon,
    required List<Color> colors,
    required VoidCallback onTap,
  }) {
    final accent = colors.first;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: accent, size: 25),
              ),
              const SizedBox(height: 7),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pembelian Barang'),
        actions: [
          IconButton(onPressed: _reload, icon: const Icon(Icons.refresh)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createPurchase,
        icon: const Icon(Icons.add_shopping_cart),
        label: const Text('Pembelian'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Menu Pembelian', style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.bold,
                )),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: _purchaseMenuTile(
                      title: 'Pemasok',
                      icon: Icons.local_shipping_outlined,
                      colors: const [Color(0xFF546E7A), Color(0xFF90A4AE)],
                      onTap: _openSuppliers,
                    )),
                    Expanded(child: _purchaseMenuTile(
                      title: 'Retur Beli',
                      icon: Icons.assignment_return_outlined,
                      colors: const [Color(0xFFEF6C00), Color(0xFFFFB74D)],
                      onTap: _openPurchaseReturns,
                    )),
                    Expanded(child: _purchaseMenuTile(
                      title: 'Hutang Pemasok',
                      icon: Icons.account_balance_wallet_outlined,
                      colors: const [Color(0xFFE65100), Color(0xFFFFB74D)],
                      onTap: _openSupplierDebts,
                    )),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextField(
              controller: _search,
              onChanged: (_) => _reload(),
              decoration: InputDecoration(
                hintText: 'Cari faktur, pemasok, atau nama toko',
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<Map<String, Object?>>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) return Center(child: Text('Gagal memuat pembelian: ${snapshot.error}'));
                final rows = snapshot.data ?? [];
                if (rows.isEmpty) return const Center(child: Text('Belum ada transaksi pembelian.'));
                return RefreshIndicator(
                  onRefresh: _reload,
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final total = row['total'] as int? ?? 0;
                      final paid = row['paid'] as int? ?? 0;
                      final returnCredit = row['return_credit'] as int? ?? 0;
                      final remaining = total - paid - returnCredit;
                      final status = row['payment_status'] as String? ?? 'unpaid';
                      final cancelled = row['status']?.toString() == 'cancelled';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          onTap: () => _showDetails(row),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          leading: CircleAvatar(
                            radius: 19,
                            backgroundColor: const Color(0xFFE8EEFF),
                            child: const Icon(Icons.inventory_2_outlined, color: Color(0xFF3157B7), size: 20),
                          ),
                          title: Text(row['invoice_number'] as String? ?? '-', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text('${row['purchase_type'] == 'online' ? 'Online • ${row['marketplace'] ?? 'Toko online'}' : 'Langsung • ${row['supplier_name'] ?? 'Pemasok'}'} • Barang: ${row['receiving_status'] == 'received' ? 'Diterima' : row['receiving_status'] == 'partial' ? 'Sebagian' : 'Belum diterima'} • Dibayar ${_money(paid)} • Sisa ${_money(remaining)}',
                              maxLines: 2, style: const TextStyle(fontSize: 11)),
                          ),
                          trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(_money(total), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              Text(cancelled ? 'Dibatalkan' : status == 'paid' ? 'Lunas' : status == 'partial' ? 'Sebagian' : 'Belum lunas',
                                style: TextStyle(fontSize: 10, color: cancelled ? Colors.red : status == 'paid' ? Colors.green : Colors.orange)),
                              if (!cancelled && remaining > 0)
                                InkWell(onTap: () => _addPayment(row),
                                  child: const Text('Bayar', style: TextStyle(fontSize: 11, color: Color(0xFF3157B7), fontWeight: FontWeight.w600))),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
