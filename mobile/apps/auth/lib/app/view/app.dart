import 'dart:async';

import 'package:ente_accounts/pages/login_page.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/locale.dart';
import 'package:ente_auth/onboarding/view/onboarding_page.dart';
import 'package:ente_auth/services/accounts/account_service.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/services/auth_theme_preferences.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/update_service.dart';
import 'package:ente_auth/services/window_listener_service.dart';
import 'package:ente_auth/ui/account/account_transition_view.dart';
import 'package:ente_auth/ui/home_page.dart';
import 'package:ente_auth/ui/settings/app_update_sheet.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_in_event.dart';
import 'package:ente_events/models/signed_out_event.dart';
import 'package:ente_logging/logging.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

class App extends StatefulWidget {
  final Locale? locale;
  final ThemeMode savedThemeMode;
  const App({
    super.key,
    this.locale = const Locale("en"),
    this.savedThemeMode = ThemeMode.system,
  });

  static void setLocale(BuildContext context, Locale newLocale) {
    _AppState state = context.findAncestorStateOfType<_AppState>()!;
    state.setLocale(newLocale);
  }

  static ThemeMode themeModeOf(BuildContext context) {
    return context.findAncestorStateOfType<_AppState>()!._themeMode;
  }

  static Future<void> setThemeMode(BuildContext context, ThemeMode themeMode) {
    return context.findAncestorStateOfType<_AppState>()!.setThemeMode(
      themeMode,
    );
  }

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver {
  static final Logger _renderErrorLogger = Logger('RenderError');
  late StreamSubscription<SignedOutEvent> _signedOutEvent;
  late StreamSubscription<SignedInEvent> _signedInEvent;
  late ThemeMode _themeMode;
  int _navigatorGeneration = AccountService.instance.generation;
  Locale? locale;
  void setLocale(Locale newLocale) {
    setState(() {
      locale = newLocale;
    });
  }

  Future<void> setThemeMode(ThemeMode themeMode) async {
    await AuthThemePreferences.setThemeMode(themeMode);
    if (mounted) {
      setState(() {
        _themeMode = themeMode;
      });
    }
  }

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    AccountService.instance.addListener(_onAccountChanged);
    _themeMode = widget.savedThemeMode;

    _signedOutEvent = Bus.instance.on<SignedOutEvent>().listen((event) {
      if (mounted) {
        setState(() {});
      }
    });
    _signedInEvent = Bus.instance.on<SignedInEvent>().listen((event) {
      UserService.instance.getUserDetailsV2().ignore();
      if (mounted) {
        setState(() {});
      }
    });
    locale = widget.locale;
    UpdateService.instance.shouldShowUpdatePrompt().then((shouldUpdate) {
      if (shouldUpdate) {
        Future.delayed(Duration.zero, () {
          if (!mounted) return;
          unawaited(
            showAppUpdateSheet(
              context,
              latestVersionInfo: UpdateService.instance.getLatestVersionInfo()!,
            ),
          );
        });
      }
    });
    super.initState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AccountService.instance.removeListener(_onAccountChanged);
    _signedOutEvent.cancel();
    _signedInEvent.cancel();
    super.dispose();
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      // The operation gate advances before storage changes. Replace routes
      // only once configuration has finished loading (or rolling back).
      if (!AccountService.instance.isSwitching) {
        _navigatorGeneration = AccountService.instance.generation;
      }
    });
  }

  @override
  Future<bool> didPopRoute() async => AccountService.instance.isSwitching;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) =>
      AccountService.instance.isSwitching;

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.resumed) {
      if (!AccountService.instance.isSwitching &&
          Configuration.instance.hasConfiguredAccount()) {
        AuthenticatorService.instance.onlineSync().ignore();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      key: ValueKey(_navigatorGeneration),
      title: "ente",
      themeMode: _themeMode,
      theme: lightThemeData,
      darkTheme: darkThemeData,
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: appSupportedLocales,
      localeListResolutionCallback: localResolutionCallBack,
      localizationsDelegates: const [
        StringsLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      routes: _getRoutes,
      builder: _materialAppBuilder,
    );
  }

  Map<String, WidgetBuilder> get _getRoutes {
    return {
      "/": (context) {
        final config = Configuration.instance;
        if (AccountStore.instance.hasPendingAccount) {
          return LoginPage(config, showBackButton: false);
        }
        if (config.hasConfiguredAccount()) {
          return const HomePage();
        }
        final hasOfflineAccount = config.hasOptedForOfflineMode();
        final shouldShowOfflineKeyUnavailableDialog =
            hasOfflineAccount && config.getOfflineSecretKey() == null;
        return !shouldShowOfflineKeyUnavailableDialog && hasOfflineAccount
            ? const HomePage()
            : OnboardingPage(
                showOfflineKeyUnavailableDialog:
                    shouldShowOfflineKeyUnavailableDialog,
              );
      },
    };
  }

  Widget _materialAppBuilder(BuildContext context, Widget? widget) {
    if (!kDebugMode) {
      Widget errorWidget = Center(
        child: Text(context.strings.somethingWentWrongMessage),
      );
      if (widget is Scaffold || widget is Navigator) {
        errorWidget = Scaffold(body: Center(child: errorWidget));
      }

      ErrorWidget.builder = (FlutterErrorDetails details) {
        _renderErrorLogger.severe(
          'Unhandled rendering error',
          details.exception,
          details.stack,
        );
        return errorWidget;
      };
    }

    if (widget != null) {
      return _wrapForMenubarMode(
        context,
        AccountTransitionView(
          isSwitching: AccountService.instance.isSwitching,
          hasPendingAccount: AccountStore.instance.hasPendingAccount,
          onCancel: AccountService.instance.cancelAddAccount,
          hasAccountError: AccountService.instance.lastError != null,
          onDismissError: AccountService.instance.clearError,
          child: widget,
        ),
      );
    }
    throw StateError('widget is null');
  }

  Widget _wrapForMenubarMode(BuildContext context, Widget child) {
    if (!WindowListenerService.instance.isMenubarMode() ||
        WindowListenerService.instance.isOneOffWindowed) {
      return child;
    }
    // Render at a larger logical size scaled down to the popover, so screens
    // designed for the full window fit without per-page changes.
    const scale = 0.85;
    final size = MediaQuery.of(context).size;
    final scaledSize = Size(size.width / scale, size.height / scale);
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox(
        width: scaledSize.width,
        height: scaledSize.height,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(size: scaledSize),
          child: child,
        ),
      ),
    );
  }
}
