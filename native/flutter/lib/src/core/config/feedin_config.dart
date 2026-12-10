class FeedinConfig {
  const FeedinConfig({
    required this.supabaseUrl,
    required this.supabasePublishableKey,
    this.googleServerClientId = '',
  });

  static const fromEnvironment = FeedinConfig(
    supabaseUrl: String.fromEnvironment(
      'FEEDIN_SUPABASE_URL',
      defaultValue: 'https://jnegupfltkfybhwpodrr.supabase.co',
    ),
    supabasePublishableKey: String.fromEnvironment(
      'FEEDIN_SUPABASE_PUBLISHABLE_KEY',
      defaultValue: String.fromEnvironment(
        'FEEDIN_SUPABASE_ANON_KEY',
        // Fallback: the feedin-live publishable key. It is client-safe by
        // design (the web app ships the same key to every visitor) and lets
        // builds without --dart-define still reach Supabase. Never put the
        // service_role key here.
        defaultValue: 'sb_publishable_dmjrPh9SfBhGO0zeMZ6LMg_7BA4lo8W',
      ),
    ),
    googleServerClientId: String.fromEnvironment(
      'GOOGLE_SERVER_CLIENT_ID',
      defaultValue: '',
    ),
  );

  final String supabaseUrl;
  final String supabasePublishableKey;

  /// The Web OAuth client ID that Supabase's "Sign in with Google" needs as the
  /// `serverClientId` so Google mints an ID token whose audience matches what
  /// Supabase expects. Empty by default — an external configuration blocker the
  /// user supplies later; until then the native Google flow stays inert.
  final String googleServerClientId;

  static const authCallbackUrl = 'feedin://auth-callback';

  bool get hasSupabaseConfig =>
      supabaseUrl.trim().isNotEmpty && supabasePublishableKey.trim().isNotEmpty;
}
