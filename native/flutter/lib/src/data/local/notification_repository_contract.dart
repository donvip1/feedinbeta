import '../../features/notifications/notification_item.dart';

abstract interface class NotificationRepositoryContract {
  Future<List<NotificationItem>> loadNotifications();
  Future<void> addNotification({
    required String title,
    required String body,
    String? route,
    String? rawType,
    String? displayName,
    String? avatarUrl,
  });
  Future<void> markRead(String notificationId);
  Future<void> markAllRead();
  Future<int> unreadCount();

  /// Unread count for the feed bell's scope only: feed + system
  /// notifications. Message and call rows are excluded — messages surface on
  /// the Chats tab badge, calls ring via CallKit — so the bell never counts
  /// them. Rows with no type (e.g. the local onboarding row) count as
  /// feed/system.
  Future<int> unreadFeedCount();

  Future<void> clear();
}

abstract interface class NotificationDeletionContract {
  Future<void> deleteNotification(String notificationId);
}
