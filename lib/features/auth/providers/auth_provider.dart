import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/telemetry/telemetry.dart';
import '../../../shared/models/user.dart';
import '../data/auth_repository.dart';

class AuthState {
  /// The saved session is being checked with the server.
  final bool initializing;

  /// While [initializing]: the server did not answer. The session is kept, and
  /// asked for again.
  final bool unreachable;
  final User? user;
  final String? error;

  const AuthState({
    this.initializing = true,
    this.unreachable = false,
    this.user,
    this.error,
  });

  bool get isAuthenticated => user != null;

  AuthState copyWith({bool? initializing, User? user, String? error}) =>
      AuthState(
        initializing: initializing ?? this.initializing,
        user: user ?? this.user,
        error: error,
      );

  AuthState get unauthenticated => const AuthState(initializing: false);
}

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  final notifier = AuthNotifier(ref.read(authRepositoryProvider));
  // Refresh tokens are single-use and rotate on every call. Once one is
  // rejected the session cannot be recovered, so drop to the login screen
  // rather than leave a signed-in shell that 401s on every tap.
  ref.read(apiClientProvider).onSessionExpired = notifier.handleSessionExpired;
  return notifier;
});

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier(this._repo) : super(const AuthState()) {
    _init();
  }

  final AuthRepository _repo;

  Timer? _checkAgain;
  bool _checking = false;

  @override
  void dispose() {
    _checkAgain?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    var saved = false;
    try {
      saved = await _repo.hasSession();
    } catch (_) {
      // Unreadable storage holds no session.
    }
    if (!mounted) return;
    if (saved) {
      await _checkSession();
    } else {
      state = const AuthState(initializing: false);
    }
  }

  /// Asks the server whose session the saved one is.
  ///
  /// Only a refusal ends it. No answer, or one that is not the API's (weak
  /// Wi-Fi, a deploy, a proxy), says nothing about the session: it is kept and
  /// asked for again every ten seconds.
  Future<void> _checkSession() async {
    if (_checking || !mounted || !state.initializing) return;
    _checking = true;
    _checkAgain?.cancel();
    try {
      final user = await _repo.getMe();
      // Given up for someone else's sign-in while it was asked.
      if (!mounted || !state.initializing) return;
      // Usage analytics (not awaited): a restored session is a sign-in,
      // before the state change so the first screen is already theirs.
      _identify(user);
      state = AuthState(initializing: false, user: user);
    } catch (e) {
      // As above, or a refused refresh (handleSessionExpired).
      if (!mounted || !state.initializing) return;
      if (e is ApiException && e.endsSession) {
        await forgetSession();
      } else {
        state = const AuthState(unreachable: true);
        _checkAgain = Timer(const Duration(seconds: 10), _checkSession);
      }
    } finally {
      _checking = false;
    }
  }

  /// "Try again", while the server cannot be reached.
  void retryCheck() {
    if (!state.initializing) return;
    state = const AuthState();
    _checkSession();
  }

  /// To the sign-in page, without asking the server: it refused the session, or
  /// cannot be reached and someone else wants to sign in.
  Future<void> forgetSession() async {
    _checkAgain?.cancel();
    state = const AuthState(initializing: false);
    await _repo.forgetSession();
  }

  Future<void> login(String email, String password) async {
    state = state.copyWith(initializing: false, error: null);
    final result = await _repo.login(email: email, password: password);
    // Usage analytics (not awaited): before the state change, so the screen it
    // leads to is already theirs.
    _identify(result.user);
    state = AuthState(initializing: false, user: result.user);
  }

  Future<void> logout() async {
    // Usage analytics: not awaited, sign-out never waits for it.
    Telemetry.signedOut();
    await _repo.logout();
    state = const AuthState(initializing: false);
  }

  /// Called by the API client when a refresh is rejected. The tokens are
  /// already cleared by then, so this only has to reset the UI.
  void handleSessionExpired() {
    if (!mounted) return;
    // An expired session is a sign-out too (not awaited).
    if (state.isAuthenticated) Telemetry.signedOut();
    state = const AuthState(initializing: false);
  }

  /// Usage analytics: who this is (user id and role only). Fire and forget.
  void _identify(User user) =>
      Telemetry.signedIn(userId: user.id, role: user.role.name);

  Future<void> refresh() async {
    try {
      final user = await _repo.getMe();
      state = state.copyWith(user: user);
    } catch (_) {}
  }
}
