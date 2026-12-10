import '../../features/messages/message_models.dart';

abstract interface class LocalMessagesRepositoryContract {
  Future<List<ConversationSummary>> loadConversations();
  Future<ConversationSummary?> loadConversation(String conversationId);
  Future<ConversationSummary?> loadConversationByServerId(
    String serverConversationId,
  );
  Future<ConversationSummary> createConversation({required String title});
  Future<void> upsertConversation(ConversationSummary conversation);
  Future<List<LocalMessage>> loadMessages(String conversationId);
  Future<List<LocalMessage>> loadPendingMessages();
  Future<void> upsertMessage(LocalMessage message);
  Future<void> queueMessage({
    required String conversationId,
    required String senderName,
    required String body,
    String? senderId,
    String? senderAvatarUrl,
    String? replyToId,
    int? expiresAtMillis,
  });
  Future<void> queueAttachment({
    required String conversationId,
    required String senderName,
    required String localPath,
    required String mediaType,
    String? senderId,
    String? senderAvatarUrl,
    String? mimeType,
    String? fileName,
    int? fileSizeBytes,
    String? caption,
    bool viewOnce = false,
    int? expiresAtMillis,
  });
  Future<void> markMessageState({
    required String messageId,
    required MessageDeliveryState deliveryState,
  });
  Future<void> markConversationSynced({
    required String conversationId,
    required String serverConversationId,
  });
  Future<void> setConversationDisappearingSeconds({
    required String conversationId,
    required int seconds,
  });
  Future<void> markConversationRead(String conversationId);

  /// Total unread messages across all conversations (sum of each
  /// conversation's pending count). Drives the Chats tab badge; it drops to
  /// zero for a conversation as soon as it is opened ([markConversationRead]).
  Future<int> totalUnreadCount();
}
