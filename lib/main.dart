import 'package:flutter/material.dart';

import 'models/auth_session.dart';
import 'models/product.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'screens/product_detail_screen.dart';
import 'services/api_service.dart';

/// Replace with your laptop's local LAN IPv4 address running FastAPI
/// (e.g., `http://192.168.1.42:8000` for a physical phone, or
/// `http://10.0.2.2:8000` for the Android Emulator).
// ignore: constant_identifier_names
const String BASE_URL = 'http://172.16.143.86:8000';

/// Centralized route names for navigation across the app.
class AppRoutes {
  AppRoutes._();

  static const String login = '/login';
  static const String home = '/home';
  static const String productDetail = '/product-detail';
}

void main() {
  runApp(PricePulseApp(apiService: ApiService(baseUrl: BASE_URL)));
}

class PricePulseApp extends StatefulWidget {
  const PricePulseApp({
    super.key,
    required this.apiService,
  });

  final ApiService apiService;

  @override
  State<PricePulseApp> createState() => _PricePulseAppState();
}

class _PricePulseAppState extends State<PricePulseApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  ThemeMode _themeMode = ThemeMode.system;
  AuthSession? _session;

  void _toggleTheme() {
    setState(() {
      final platformBrightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final currentlyDark = _themeMode == ThemeMode.dark ||
          (_themeMode == ThemeMode.system &&
              platformBrightness == Brightness.dark);
      _themeMode = currentlyDark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  void _handleAuthenticated(AuthSession session) {
    setState(() => _session = session);
    _navigatorKey.currentState?.pushNamedAndRemoveUntil(
      AppRoutes.home,
      (route) => false,
    );
  }

  void _handleLogout() {
    widget.apiService.setAuthToken(null);
    setState(() => _session = null);
    _navigatorKey.currentState?.pushNamedAndRemoveUntil(
      AppRoutes.login,
      (route) => false,
    );
  }

  void _openProductDetail(TrackedProduct product) {
    _navigatorKey.currentState?.pushNamed(
      AppRoutes.productDetail,
      arguments: product,
    );
  }

  ThemeData _buildTheme(Brightness brightness) {
    const seedColor = Color(0xFF0F766E);
    final colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surfaceContainerHighest.withAlpha(115),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: colorScheme.outlineVariant.withAlpha(128),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: colorScheme.primary,
            width: 1.8,
          ),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PricePulse AI',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      themeMode: _themeMode,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      initialRoute: AppRoutes.login,
      onGenerateRoute: (settings) {
        switch (settings.name) {
          case AppRoutes.home:
            return MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => HomeScreen(
                apiService: widget.apiService,
                session: _session ?? AuthSession.guest(),
                themeMode: _themeMode,
                onToggleTheme: _toggleTheme,
                onOpenProduct: _openProductDetail,
                onLogout: _handleLogout,
              ),
            );
          case AppRoutes.productDetail:
            final product = settings.arguments as TrackedProduct;
            return MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => ProductDetailScreen(
                product: product,
                apiService: widget.apiService,
              ),
            );
          case AppRoutes.login:
          default:
            return MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => LoginScreen(
                apiService: widget.apiService,
                themeMode: _themeMode,
                onToggleTheme: _toggleTheme,
                onAuthenticated: _handleAuthenticated,
              ),
            );
        }
      },
    );
  }
}
