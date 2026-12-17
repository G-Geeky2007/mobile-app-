import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/auth_session.dart';
import '../models/product.dart';
import '../services/api_service.dart';
import '../widgets/product_card.dart';

/// Dashboard displaying tracked products, target badges, swipe-to-delete,
/// and a Floating Action Button to add a new product URL + target price.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.apiService,
    required this.session,
    required this.themeMode,
    required this.onToggleTheme,
    required this.onOpenProduct,
    required this.onLogout,
  });

  final ApiService apiService;
  final AuthSession session;
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;
  final ValueChanged<TrackedProduct> onOpenProduct;
  final VoidCallback onLogout;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<TrackedProduct> _products = [];
  bool _isLoading = true;
  bool _isOffline = false;

  @override
  void initState() {
    super.initState();
    _isOffline = widget.session.isOfflineMode;
    _loadProducts();
  }

  Future<void> _loadProducts() async {
    setState(() => _isLoading = true);
    final result = await widget.apiService.fetchProducts();
    if (!mounted) return;
    setState(() {
      _products = result.products;
      _isOffline = result.fromFallback;
      _isLoading = false;
    });
  }

  Future<void> _deleteProduct(int index, TrackedProduct product) async {
    setState(() {
      _products.removeAt(index);
    });

    await widget.apiService.deleteProduct(product.id);
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Removed "${product.title}"'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () {
              if (!mounted) return;
              setState(() {
                final restoreIndex = index.clamp(0, _products.length);
                _products.insert(restoreIndex, product);
              });
            },
          ),
        ),
      );
  }

  Future<void> _showAddProductSheet() async {
    final added = await showModalBottomSheet<TrackedProduct>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => _AddProductSheet(
        apiService: widget.apiService,
      ),
    );

    if (added != null && mounted) {
      setState(() {
        final existingIdx = _products.indexWhere((p) => p.id == added.id);
        if (existingIdx >= 0) {
          _products[existingIdx] = added;
        } else {
          _products.insert(0, added);
        }
        _isOffline = widget.apiService.isOfflineMode;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isOffline
                ? 'Added "${added.title}" (offline demo mode)'
                : 'Now tracking "${added.title}"',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final targetMetCount = _products.where((p) => p.isTargetMet).length;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('PricePulse'),
            Text(
              widget.session.isGuest
                  ? (_isOffline ? 'Guest Demo' : 'Guest Account')
                  : widget.session.email,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          if (_isOffline)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Chip(
                visualDensity: VisualDensity.compact,
                side: BorderSide.none,
                backgroundColor: colors.tertiaryContainer,
                label: Text(
                  'Demo',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onTertiaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          IconButton(
            tooltip: isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
            onPressed: widget.onToggleTheme,
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout_rounded),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadProducts,
              child: _products.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(32),
                      children: [
                        const SizedBox(height: 80),
                        Icon(
                          Icons.price_check_rounded,
                          size: 64,
                          color: colors.primary.withAlpha(178),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'No tracked products yet',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Tap "Track Product" below to paste a link and set your target price.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                      itemCount: _products.length + 1,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return _DashboardSummaryBanner(
                            totalTracked: _products.length,
                            targetMetCount: targetMetCount,
                          );
                        }
                        final productIndex = index - 1;
                        final product = _products[productIndex];
                        return ProductCard(
                          product: product,
                          onTap: () => widget.onOpenProduct(product),
                          onDismissed: () =>
                              _deleteProduct(productIndex, product),
                        );
                      },
                    ),
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddProductSheet,
        icon: const Icon(Icons.add_link_rounded),
        label: const Text('Track Product'),
      ),
    );
  }
}

class _DashboardSummaryBanner extends StatelessWidget {
  const _DashboardSummaryBanner({
    required this.totalTracked,
    required this.targetMetCount,
  });

  final int totalTracked;
  final int targetMetCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            colors.primaryContainer.withAlpha(217),
            colors.secondaryContainer.withAlpha(191),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(
            Icons.notifications_active_outlined,
            color: colors.onPrimaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '$totalTracked tracked • $targetMetCount at or below target',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colors.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Text(
            'Swipe ← delete',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onPrimaryContainer.withAlpha(204),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddProductSheet extends StatefulWidget {
  const _AddProductSheet({required this.apiService});

  final ApiService apiService;

  @override
  State<_AddProductSheet> createState() => _AddProductSheetState();
}

class _AddProductSheetState extends State<_AddProductSheet> {
  static const List<({String code, String symbol})> _supportedCurrencies = [
    (code: 'INR', symbol: '₹'),
    (code: 'USD', symbol: '\$'),
  ];

  static const List<String> _indianStoreKeywords = [
    'flipkart',
    'myntra',
    'croma',
    'ajio',
    'meesho',
    'nykaa',
    'tatacliq',
    'snapdeal',
  ];

  final _formKey = GlobalKey<FormState>();
  final _urlController = TextEditingController();
  final _targetPriceController = TextEditingController();
  String _selectedCurrency = 'INR';
  bool _currencyManuallySelected = false;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _urlController.dispose();
    _targetPriceController.dispose();
    super.dispose();
  }

  String? _inferCurrencyFromUrl(String rawUrl) {
    final trimmed = rawUrl.trim().toLowerCase();
    if (trimmed.isEmpty) return null;
    final host = Uri.tryParse(trimmed)?.host.toLowerCase() ?? trimmed;
    if (host.endsWith('.in') ||
        _indianStoreKeywords.any((store) => host.contains(store))) {
      return 'INR';
    }
    if (host.contains('amazon.com') || host.endsWith('.com')) {
      return 'USD';
    }
    return null;
  }

  void _handleUrlChanged(String value) {
    if (_errorMessage != null) {
      setState(() => _errorMessage = null);
    }
    if (_currencyManuallySelected) return;
    final inferred = _inferCurrencyFromUrl(value);
    if (inferred != null && inferred != _selectedCurrency) {
      setState(() => _selectedCurrency = inferred);
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isNotEmpty) {
      _urlController.text = text;
      _handleUrlChanged(text);
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    final rawTarget = _targetPriceController.text.trim();
    final double? targetPrice =
        rawTarget.isEmpty ? null : double.parse(rawTarget);

    try {
      final result = await widget.apiService.addProduct(
        url: _urlController.text,
        targetPrice: targetPrice,
        currency: _selectedCurrency,
      );

      if (!mounted) return;
      Navigator.of(context).pop(result.product);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 24),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Track a New Product',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Paste a product URL and set the price you want to wait for.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            TextFormField(
              controller: _urlController,
              enabled: !_isSaving,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              onChanged: _handleUrlChanged,
              decoration: InputDecoration(
                labelText: 'Product URL',
                hintText: 'https://www.amazon.in/dp/...',
                prefixIcon: const Icon(Icons.link_rounded),
                suffixIcon: IconButton(
                  tooltip: 'Paste from clipboard',
                  onPressed: _isSaving ? null : _pasteFromClipboard,
                  icon: const Icon(Icons.content_paste_rounded),
                ),
              ),
              validator: (value) {
                final text = value?.trim() ?? '';
                if (text.isEmpty) return 'Please paste a product URL';
                final uri = Uri.tryParse(text);
                if (uri == null ||
                    (!uri.isScheme('http') && !uri.isScheme('https')) ||
                    uri.host.isEmpty) {
                  return 'Enter a valid http:// or https:// URL';
                }
                return null;
              },
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest.withAlpha(115),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: colors.outlineVariant.withAlpha(128),
                    ),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedCurrency,
                      borderRadius: BorderRadius.circular(14),
                      dropdownColor: colors.surfaceContainerHigh,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colors.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                      onChanged: _isSaving
                          ? null
                          : (value) {
                              if (value == null) return;
                              setState(() {
                                _selectedCurrency = value;
                                _currencyManuallySelected = true;
                              });
                            },
                      items: _supportedCurrencies
                          .map(
                            (c) => DropdownMenuItem<String>(
                              value: c.code,
                              child: Text('${c.symbol} ${c.code}'),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextFormField(
                    controller: _targetPriceController,
                    enabled: !_isSaving,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: 'Target Price (optional)',
                      hintText: _selectedCurrency == 'INR' ? 'Auto (10% off)' : 'Auto (10% off)',
                      helperText: 'Leave blank for 10% below live price',
                      prefixIcon: const Icon(Icons.savings_outlined),
                    ),
                    validator: (value) {
                      final trimmed = (value ?? '').trim();
                      if (trimmed.isEmpty) return null;
                      final parsed = double.tryParse(trimmed);
                      if (parsed == null || parsed <= 0) {
                        return 'Enter a valid price greater than 0';
                      }
                      return null;
                    },
                  ),
                ),
              ],
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      color: colors.onErrorContainer,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onErrorContainer,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _isSaving ? null : _submit,
              icon: _isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.track_changes_rounded),
              label: Text(_isSaving ? 'Adding...' : 'Start Tracking'),
            ),
          ],
        ),
      ),
    );
  }
}
