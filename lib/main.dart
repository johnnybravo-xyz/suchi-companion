import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app_licenses.dart';
import 'app/app_services.dart';
import 'app/lifecycle_privacy_shield.dart';
import 'app/display_environment.dart';
import 'auth/pair_screen.dart';
import 'auth/session_controller.dart';
import 'l10n/l10n.dart';
import 'scan/background_upload.dart';
import 'scan/scan_database.dart';
import 'shell/shell.dart';
import 'theme/suchi_theme.dart';
import 'widgets/suchi_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await const WorkmanagerBackgroundUploadTaskGateway().initialize();
  registerBundledLicenses();
  runApp(const DisplayEnvironmentScope(child: _Bootstrap()));
}

class _Bootstrap extends StatefulWidget {
  const _Bootstrap();

  @override
  State<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<_Bootstrap> {
  late Future<AppServices> _services;

  @override
  void initState() {
    super.initState();
    _services = AppServices.create();
  }

  void _retry() => setState(() => _services = AppServices.create());

  @override
  Widget build(BuildContext context) => FutureBuilder<AppServices>(
    future: _services,
    builder: (context, snapshot) {
      if (snapshot.data case final services?) {
        return SuchiMobileApp(services: services);
      }
      return MaterialApp(
        title: 'Suchi Companion',
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: SuchiTheme.light,
        darkTheme: SuchiTheme.dark,
        themeMode: ThemeMode.system,
        themeAnimationDuration:
            MediaQuery.maybeDisableAnimationsOf(context) == true
            ? Duration.zero
            : const Duration(milliseconds: 180),
        themeAnimationCurve: Curves.easeOutCubic,
        builder: _themedSystemChrome,
        scrollBehavior: const SuchiScrollBehavior(),
        home: snapshot.hasError
            ? Builder(
                builder: (context) => Scaffold(
                  body: SafeArea(
                    child: EmptyState(
                      title: context.l10n.startFailed,
                      message: isUnsupportedLocalStorageError(snapshot.error)
                          ? context.l10n.storageUnsupported
                          : context.l10n.storageOpenFailed,
                      icon: Icons.error_outline,
                      action: FilledButton(
                        onPressed: _retry,
                        child: Text(context.l10n.tryAgain),
                      ),
                    ),
                  ),
                ),
              )
            : const _SessionLoadingScreen(),
      );
    },
  );
}

class SuchiMobileApp extends StatefulWidget {
  const SuchiMobileApp({required this.services, super.key});

  final AppServices services;

  @override
  State<SuchiMobileApp> createState() => _SuchiMobileAppState();
}

class _SuchiMobileAppState extends State<SuchiMobileApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.services.shareImport.start());
    });
  }

  @override
  void dispose() {
    unawaited(widget.services.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LifecyclePrivacyShield(
    onConceal: widget.services.onAppConcealed,
    onResume: widget.services.onAppResumed,
    onMemoryPressure: widget.services.onMemoryPressure,
    child: ListenableBuilder(
      listenable: widget.services.settings,
      builder: (context, _) => MaterialApp(
        title: 'Suchi Companion',
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: SuchiTheme.light,
        darkTheme: SuchiTheme.dark,
        themeMode: widget.services.settings.themeMode,
        themeAnimationDuration:
            MediaQuery.maybeDisableAnimationsOf(context) == true
            ? Duration.zero
            : const Duration(milliseconds: 180),
        themeAnimationCurve: Curves.easeOutCubic,
        builder: _themedSystemChrome,
        scrollBehavior: const SuchiScrollBehavior(),
        home: ListenableBuilder(
          listenable: widget.services.session,
          builder: (context, _) => switch (widget.services.session.state) {
            SessionState.loading => const _SessionLoadingScreen(),
            SessionState.signedIn || SessionState.offline => SuchiShell(
              key: ValueKey(widget.services.session.state),
              services: widget.services,
            ),
            SessionState.signedOut ||
            SessionState.verifying ||
            SessionState.expired => PairScreen(
              session: widget.services.session,
              offlineDocuments: widget.services.offlineDocuments,
            ),
          },
        ),
      ),
    ),
  );
}

Widget _themedSystemChrome(BuildContext context, Widget? child) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: SuchiColors.of(context).surface,
      systemNavigationBarIconBrightness: dark
          ? Brightness.light
          : Brightness.dark,
    ),
    child: DisplayEnvironmentMediaQuery(
      child: child ?? const SizedBox.shrink(),
    ),
  );
}

class _SessionLoadingScreen extends StatelessWidget {
  const _SessionLoadingScreen();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: SafeArea(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BrandMark(size: 58),
            SizedBox(height: 18),
            CircularProgressIndicator(),
          ],
        ),
      ),
    ),
  );
}
