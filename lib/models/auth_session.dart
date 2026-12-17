/// Represents the authenticated (or guest/offline) user session.
class AuthSession {
  final String token;
  final String email;
  final String name;
  final bool isGuest;
  final bool isOfflineMode;

  const AuthSession({
    required this.token,
    required this.email,
    required this.name,
    this.isGuest = false,
    this.isOfflineMode = false,
  });

  /// Creates a demo guest session for immediate testing without a server.
  factory AuthSession.guest() {
    return const AuthSession(
      token: 'guest-demo-token',
      email: 'guest@pricepulse.demo',
      name: 'Guest Explorer',
      isGuest: true,
      isOfflineMode: true,
    );
  }

  /// Creates an offline fallback session when the FastAPI backend is unreachable.
  factory AuthSession.offlineFallback({required String email}) {
    final displayName = email.contains('@') ? email.split('@').first : 'Demo User';
    return AuthSession(
      token: 'offline-demo-token',
      email: email,
      name: displayName,
      isGuest: false,
      isOfflineMode: true,
    );
  }

  /// Parses the JSON payload returned by `POST /login`.
  factory AuthSession.fromJson(
    Map<String, dynamic> json, {
    required String fallbackEmail,
  }) {
    final userMap = json['user'] is Map<String, dynamic>
        ? json['user'] as Map<String, dynamic>
        : const <String, dynamic>{};

    final token = (json['access_token'] ?? json['token'] ?? '').toString();
    final email = (userMap['email'] ?? json['email'] ?? fallbackEmail).toString();
    final name = (userMap['name'] ??
            json['name'] ??
            (email.contains('@') ? email.split('@').first : 'User'))
        .toString();

    return AuthSession(
      token: token,
      email: email,
      name: name,
      isGuest: json['is_guest'] == true,
      isOfflineMode: false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'access_token': token,
      'user': {
        'email': email,
        'name': name,
      },
      'is_guest': isGuest,
      'is_offline_mode': isOfflineMode,
    };
  }
}
