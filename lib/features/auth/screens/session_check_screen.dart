import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/app_colors.dart';
import '../../../shared/widgets/gradient_button.dart';
import '../../../shared/widgets/vistar_brand.dart';
import '../providers/auth_provider.dart';

/// Shown while the saved session is checked with the server, and says so when
/// the server cannot be reached.
class SessionCheckScreen extends ConsumerWidget {
  const SessionCheckScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unreachable = ref.watch(authProvider.select((s) => s.unreachable));
    return Scaffold(
      backgroundColor: Colors.transparent,
      // The orbit loader is the app's first impression, and it is what
      // the session-restore wait is spent on — a bare spinner wasted it.
      body: AmbientBackground(
        showWatermark: false,
        child: Center(
          child: unreachable ? const _Unreachable() : const SplashOrbitLoader(),
        ),
      ),
    );
  }
}

class _Unreachable extends ConsumerWidget {
  const _Unreachable();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.read(authProvider.notifier);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off_rounded, size: 48, color: context.c.txt3),
              const SizedBox(height: 14),
              Text(
                'Cannot reach the server',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.c.txt,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'You are still signed in. The app opens by itself once the server answers.',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.c.txt2, fontSize: 14, height: 1.5),
              ),
              const SizedBox(height: 24),
              GradientButton(
                label: 'Try again',
                icon: Icons.refresh_rounded,
                onPressed: session.retryCheck,
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: session.forgetSession,
                child: const Text('Sign in as someone else'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
