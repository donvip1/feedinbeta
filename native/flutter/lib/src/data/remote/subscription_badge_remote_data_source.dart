import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/feed/immersive/subscription_badge_images.dart';

/// Which subscription badge (if any) a user has earned next to their display
/// name in the feed. Mirrors the web `VerifiedBadge` component
/// (`src/components/profile/VerifiedBadge.tsx`): an active row in
/// `user_subscriptions` joined to the tier name in `subscription_tiers`.
///
/// * [premium] — the tier name contains "premium" → `badge-premium.png`.
/// * [pro] — the tier name contains "pro" or "popular" → `badge-pro.png`.
/// * [none] — no active subscription, or a tier that earns no badge.
///
/// The badge is driven only by real subscription state. Nobody is subscribed
/// yet, so today every lookup resolves to [none] and the feed renders exactly
/// as before.
enum SubscriptionBadge {
  none,
  premium,
  pro;

  /// Decoded PNG bytes for the badge artwork, or null when no badge is
  /// earned. The artwork is embedded as base64 (see
  /// `subscription_badge_images.dart`) because the project's GitHub push
  /// route only carries UTF-8 text and cannot push binary asset files.
  Uint8List? get imageBytes {
    switch (this) {
      case SubscriptionBadge.premium:
        return subscriptionBadgePremiumBytes;
      case SubscriptionBadge.pro:
        return subscriptionBadgeProBytes;
      case SubscriptionBadge.none:
        return null;
    }
  }
}

/// Live subscription-badge lookup for the feed creator header.
///
/// Talks to `user_subscriptions` (columns: `user_id`, `tier_id`, `status`,
/// `current_period_start`/`current_period_end`) and `subscription_tiers`
/// (`id`, `name`), both defined in the native schema
/// `supabase/migrations/20260624000500_native_money_p2p_schema.sql`. The
/// queries are the same ones the web `VerifiedBadge` runs with the same
/// Supabase project, so the same RLS rules apply.
///
/// Results are cached in memory for 30 minutes per user, like the web cache,
/// so scrolling a feed of repeat creators does not re-query per card. All
/// methods degrade gracefully when Supabase is not configured or the query
/// fails: the lookup resolves to [SubscriptionBadge.none] and no badge
/// renders.
class SubscriptionBadgeRemoteDataSource {
  const SubscriptionBadgeRemoteDataSource({required this.isConfigured});

  /// Convenience factory used by hosts that cannot see the app config:
  /// detects configuration from whether the Supabase singleton exists.
  /// Same auto-detect pattern as the social-graph data source.
  factory SubscriptionBadgeRemoteDataSource.autoDetect() {
    return SubscriptionBadgeRemoteDataSource(
      isConfigured: _supabaseAvailable(),
    );
  }

  final bool isConfigured;

  static const _subscriptionsTable = 'user_subscriptions';
  static const _tiersTable = 'subscription_tiers';

  /// In-memory cache lifetime, matching the web `VerifiedBadge` 30-minute TTL.
  static const _cacheTtl = Duration(minutes: 30);

  static final Map<String, _CachedBadge> _cache = {};

  static bool _supabaseAvailable() {
    try {
      // Accessing the instance throws if Supabase was never initialised.
      Supabase.instance.client;
      return true;
    } catch (_) {
      return false;
    }
  }

  SupabaseClient? get _client {
    if (!isConfigured) return null;
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// The badge [userId] has earned from their active subscription, or
  /// [SubscriptionBadge.none] when they have none. Never throws.
  Future<SubscriptionBadge> fetchBadgeFor(String userId) async {
    if (userId.isEmpty) return SubscriptionBadge.none;

    final cached = _cache[userId];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) < _cacheTtl) {
      return cached.badge;
    }

    final badge = await _fetchBadge(userId);
    _cache[userId] = _CachedBadge(badge, DateTime.now());
    return badge;
  }

  Future<SubscriptionBadge> _fetchBadge(String userId) async {
    final client = _client;
    if (client == null) return SubscriptionBadge.none;

    try {
      final subscription = await client
          .from(_subscriptionsTable)
          .select('tier_id')
          .eq('user_id', userId)
          .eq('status', 'active')
          .maybeSingle();
      final tierId = subscription?['tier_id']?.toString();
      if (tierId == null || tierId.isEmpty) return SubscriptionBadge.none;

      final tier = await client
          .from(_tiersTable)
          .select('name')
          .eq('id', tierId)
          .maybeSingle();
      final plan = tier?['name']?.toString().toLowerCase() ?? '';
      return _badgeForPlan(plan);
    } catch (_) {
      // A failed lookup must never break the feed — the creator simply
      // renders without a badge, as if unsubscribed.
      return SubscriptionBadge.none;
    }
  }

  /// Same plan-name mapping as the web `VerifiedBadge.getBadgeSrc`.
  static SubscriptionBadge _badgeForPlan(String plan) {
    if (plan.contains('premium')) return SubscriptionBadge.premium;
    if (plan.contains('pro') || plan.contains('popular')) {
      return SubscriptionBadge.pro;
    }
    return SubscriptionBadge.none;
  }

  /// Drop cached badge data, for one user or for everyone (e.g. after a
  /// subscription change). Mirrors the web `invalidateVerifiedBadgeCache`.
  static void invalidateBadgeCache([String? userId]) {
    if (userId != null) {
      _cache.remove(userId);
    } else {
      _cache.clear();
    }
  }
}

class _CachedBadge {
  const _CachedBadge(this.badge, this.fetchedAt);

  final SubscriptionBadge badge;
  final DateTime fetchedAt;
}
