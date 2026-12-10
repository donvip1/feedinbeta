/**
 * Durable web send queue ("outbox") for FeedIn chat.
 *
 * Modelled on the Flutter outbox
 * (`native/flutter/lib/src/features/communication/data/outbox.dart`):
 * every send lives in the queue from enqueue until the server acknowledges
 * it, so a failed send survives reloads, offline periods and crashes.
 *
 * Differences from Flutter, forced by the web side:
 *  - Flutter stores only the message id because the message body lives in its
 *    local SQLite message table. The web app has no local message table, so
 *    each entry carries the full send payload (text / media URL / reply id)
 *    needed to re-attempt the send after a reload.
 *  - Flutter uses sqflite; the web uses IndexedDB (see "Storage" below).
 *
 * Guarantees, copied from Flutter:
 *  - Capped exponential backoff with jitter — retries at ~2^n seconds,
 *    capped at `CHAT_OUTBOX_MAX_BACKOFF_MS`, never a hot loop.
 *  - Permanent-vs-transient classification — a permanent failure
 *    (validation / permission / unauthorized) dead-letters immediately
 *    instead of retrying a request that can never succeed.
 *  - Attempt ceiling — after `CHAT_OUTBOX_MAX_ATTEMPTS` transient failures
 *    the entry is dead-lettered and surfaced to the UI for manual retry.
 *    Nothing retries forever; nothing is silently dropped.
 *
 * Storage: IndexedDB (`feedin_chat_outbox`, store `outbox`), a dedicated
 * database — not the shared `feedin_cache` DB — so the queue needs no
 * migration of the cache manager and cannot corrupt cached feed/chat data.
 * IndexedDB (not localStorage) because the queue is written on every send
 * and queried by due-time: localStorage is synchronous (blocks the UI
 * thread on every write), has a ~5 MB quota shared with everything else,
 * and has no indexes. If IndexedDB is unavailable (e.g. private mode in
 * some browsers) the queue falls back to a localStorage mirror with the
 * same API, so sends still survive a reload; the fallback is best-effort
 * and logs a warning.
 *
 * This module is transport-agnostic: it stores entries and classifies
 * errors, but never calls Supabase. The send attempt itself lives in
 * `ModernChatInterface`, which owns the `send_message` RPC / media insert.
 */

export const CHAT_OUTBOX_MAX_ATTEMPTS = 8;
export const CHAT_OUTBOX_BASE_BACKOFF_MS = 2_000;
export const CHAT_OUTBOX_MAX_BACKOFF_MS = 15 * 60_000;
const CHAT_OUTBOX_CLAIM_LIMIT = 20;

const IDB_NAME = 'feedin_chat_outbox';
const IDB_VERSION = 1;
const IDB_STORE = 'outbox';
const LS_KEY = 'feedin_chat_outbox_v1';

/** Everything needed to (re-)attempt one send. */
export interface OutboxPayload {
  messageId: string;
  conversationId: string;
  senderId: string;
  content: string;
  mediaUrl: string | null;
  mediaType: string | null;
  replyToId: string | null;
  createdAt: string;
}

export interface OutboxEntry extends OutboxPayload {
  enqueuedAt: number;
  attempts: number;
  nextAttemptAt: number;
  isDead: boolean;
  lastError: string | null;
}

export type SendFailureKind = 'transient' | 'permanent' | 'already-sent';

export interface ClassifiedSendError {
  kind: SendFailureKind;
  /** Human-readable reason, stored on the entry as `lastError`. */
  reason: string;
}

function errorMessage(error: unknown): string {
  if (error instanceof Error) return error.message;
  if (typeof error === 'object' && error !== null && 'message' in error) {
    return String((error as { message: unknown }).message);
  }
  return String(error);
}

function errorStatus(error: unknown): number | null {
  if (typeof error === 'object' && error !== null && 'status' in error) {
    const status = (error as { status: unknown }).status;
    return typeof status === 'number' ? status : null;
  }
  return null;
}

function errorCode(error: unknown): string | null {
  if (typeof error === 'object' && error !== null && 'code' in error) {
    const code = (error as { code: unknown }).code;
    return typeof code === 'string' ? code : null;
  }
  return null;
}

/**
 * Classify a send failure, mirroring Flutter's `CommError.isTransient`.
 *
 * - `already-sent`: the row already exists under this id (Postgres unique
 *   violation `23505` / HTTP 409). The first attempt actually landed and
 *   only the acknowledgement was lost, so the send must NOT be retried —
 *   the caller treats it as success.
 * - `permanent`: the request can never succeed by retrying — HTTP
 *   400/401/403/404/422, Postgres data/permission errors (`22xxx`,
 *   `42xxx`, other `23xxx`). Dead-letters immediately.
 * - `transient`: everything else — network failures (`Failed to fetch`,
 *   `NetworkError`, offline), HTTP 429 / 5xx, timeouts, unknown errors.
 *   Retried with backoff until the attempt ceiling.
 */
export function classifySendError(error: unknown): ClassifiedSendError {
  const message = errorMessage(error);
  const status = errorStatus(error);
  const code = errorCode(error);
  const reason = code ? `${code}: ${message}` : message;

  if (code === '23505' || status === 409) {
    return { kind: 'already-sent', reason };
  }

  if (status !== null) {
    if (status === 429 || status >= 500 || status === 0) {
      return { kind: 'transient', reason };
    }
    if ([400, 401, 403, 404, 422].includes(status)) {
      return { kind: 'permanent', reason };
    }
  }

  if (code) {
    // Postgres: 22xxx data exception, 42xxx syntax/permission,
    // 23xxx integrity constraint (other than the 23505 duplicate above).
    if (/^(22|42|23)/.test(code)) {
      return { kind: 'permanent', reason };
    }
  }

  if (
    /failed to fetch|networkerror|network request failed|offline|timeout|timed out|abort/i.test(
      message,
    )
  ) {
    return { kind: 'transient', reason };
  }

  // Unknown failures are retried rather than dropped: a wrong guess here
  // only costs a few backoff retries before the attempt ceiling dead-letters.
  return { kind: 'transient', reason };
}

/**
 * `base * 2^(attempts-1)` capped at `CHAT_OUTBOX_MAX_BACKOFF_MS`, plus up
 * to 25% jitter — the same formula as Flutter's `_backoffMillis`.
 */
export function computeBackoffMs(
  attempts: number,
  random: () => number = Math.random,
): number {
  const exp = CHAT_OUTBOX_BASE_BACKOFF_MS * Math.pow(2, attempts - 1);
  const capped = Math.min(exp, CHAT_OUTBOX_MAX_BACKOFF_MS);
  const jitter = random() * 0.25 * capped;
  return Math.round(capped + jitter);
}

// ---------------------------------------------------------------------------
// Storage backends (same interface; IndexedDB preferred, localStorage fallback)
// ---------------------------------------------------------------------------

interface OutboxStore {
  getAll(): Promise<OutboxEntry[]>;
  put(entry: OutboxEntry): Promise<void>;
  remove(messageId: string): Promise<void>;
}

function idbRequest<T>(request: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
}

class IndexedDBOutboxStore implements OutboxStore {
  private dbPromise: Promise<IDBDatabase> | null = null;

  private getDB(): Promise<IDBDatabase> {
    if (!this.dbPromise) {
      this.dbPromise = new Promise((resolve, reject) => {
        if (typeof indexedDB === 'undefined') {
          reject(new Error('IndexedDB is not available'));
          return;
        }
        const request = indexedDB.open(IDB_NAME, IDB_VERSION);
        request.onerror = () => reject(request.error);
        request.onsuccess = () => resolve(request.result);
        request.onupgradeneeded = () => {
          const db = request.result;
          if (!db.objectStoreNames.contains(IDB_STORE)) {
            const store = db.createObjectStore(IDB_STORE, { keyPath: 'messageId' });
            store.createIndex('next_attempt_at', 'nextAttemptAt');
            store.createIndex('conversation_id', 'conversationId');
            store.createIndex('is_dead', 'isDead');
          }
        };
      });
    }
    return this.dbPromise;
  }

  async getAll(): Promise<OutboxEntry[]> {
    const db = await this.getDB();
    return idbRequest(db.transaction(IDB_STORE, 'readonly').objectStore(IDB_STORE).getAll());
  }

  async put(entry: OutboxEntry): Promise<void> {
    const db = await this.getDB();
    const tx = db.transaction(IDB_STORE, 'readwrite');
    tx.objectStore(IDB_STORE).put(entry);
    await new Promise<void>((resolve, reject) => {
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error);
    });
  }

  async remove(messageId: string): Promise<void> {
    const db = await this.getDB();
    const tx = db.transaction(IDB_STORE, 'readwrite');
    tx.objectStore(IDB_STORE).delete(messageId);
    await new Promise<void>((resolve, reject) => {
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error);
    });
  }
}

class LocalStorageOutboxStore implements OutboxStore {
  private read(): OutboxEntry[] {
    try {
      const raw = localStorage.getItem(LS_KEY);
      return raw ? (JSON.parse(raw) as OutboxEntry[]) : [];
    } catch {
      return [];
    }
  }

  private write(entries: OutboxEntry[]): void {
    localStorage.setItem(LS_KEY, JSON.stringify(entries));
  }

  async getAll(): Promise<OutboxEntry[]> {
    return this.read();
  }

  async put(entry: OutboxEntry): Promise<void> {
    const entries = this.read().filter((item) => item.messageId !== entry.messageId);
    entries.push(entry);
    this.write(entries);
  }

  async remove(messageId: string): Promise<void> {
    this.write(this.read().filter((item) => item.messageId !== messageId));
  }
}

// ---------------------------------------------------------------------------
// Queue
// ---------------------------------------------------------------------------

export class ChatOutbox {
  readonly maxAttempts = CHAT_OUTBOX_MAX_ATTEMPTS;

  private store: OutboxStore = new IndexedDBOutboxStore();
  private storeReady: Promise<OutboxStore> | null = null;

  private async getStore(): Promise<OutboxStore> {
    if (!this.storeReady) {
      this.storeReady = (async () => {
        try {
          // Probe IndexedDB; fall back to localStorage if it cannot open.
          await this.store.getAll();
          return this.store;
        } catch (error) {
          console.warn(
            '[ChatOutbox] IndexedDB unavailable, falling back to localStorage:',
            error,
          );
          this.store = new LocalStorageOutboxStore();
          return this.store;
        }
      })();
    }
    return this.storeReady;
  }

  /** Enqueue a send (idempotent on message id). Due immediately. */
  async enqueue(payload: OutboxPayload): Promise<OutboxEntry> {
    const store = await this.getStore();
    const existing = (await store.getAll()).find(
      (item) => item.messageId === payload.messageId,
    );
    if (existing) return existing;
    const now = Date.now();
    const entry: OutboxEntry = {
      ...payload,
      enqueuedAt: now,
      attempts: 0,
      nextAttemptAt: now,
      isDead: false,
      lastError: null,
    };
    await store.put(entry);
    return entry;
  }

  /** Entries due for a delivery attempt, oldest first. */
  async claimDue(
    nowMillis: number,
    limit: number = CHAT_OUTBOX_CLAIM_LIMIT,
    conversationId?: string,
  ): Promise<OutboxEntry[]> {
    const store = await this.getStore();
    return (await store.getAll())
      .filter(
        (entry) =>
          !entry.isDead &&
          entry.nextAttemptAt <= nowMillis &&
          (conversationId === undefined || entry.conversationId === conversationId),
      )
      .sort((a, b) => a.nextAttemptAt - b.nextAttemptAt)
      .slice(0, limit);
  }

  /** All queued entries for a conversation (pending and dead-lettered). */
  async entriesForConversation(conversationId: string): Promise<OutboxEntry[]> {
    const store = await this.getStore();
    return (await store.getAll())
      .filter((entry) => entry.conversationId === conversationId)
      .sort((a, b) => a.enqueuedAt - b.enqueuedAt);
  }

  /** Dead-lettered entries for the "failed messages" UI. */
  async deadLetters(conversationId?: string): Promise<OutboxEntry[]> {
    const store = await this.getStore();
    return (await store.getAll()).filter(
      (entry) =>
        entry.isDead &&
        (conversationId === undefined || entry.conversationId === conversationId),
    );
  }

  /** The server acknowledged the message — remove it from the queue. */
  async markSent(messageId: string): Promise<void> {
    const store = await this.getStore();
    await store.remove(messageId);
  }

  /** Alias for markSent: dropping an entry (e.g. the user deleted it). */
  remove(messageId: string): Promise<void> {
    return this.markSent(messageId);
  }

  /**
   * Record a failed attempt. Transient errors reschedule with backoff until
   * `maxAttempts`; permanent errors dead-letter immediately. Returns the
   * updated entry, or null if it is no longer queued.
   */
  async markFailed(
    messageId: string,
    error: ClassifiedSendError,
    nowMillis: number,
  ): Promise<OutboxEntry | null> {
    const store = await this.getStore();
    const entry = (await store.getAll()).find((item) => item.messageId === messageId);
    if (!entry) return null;
    const attempts = entry.attempts + 1;
    const dead = error.kind === 'permanent' || attempts >= this.maxAttempts;
    const updated: OutboxEntry = {
      ...entry,
      attempts,
      lastError: error.reason,
      isDead: dead,
      nextAttemptAt: dead ? nowMillis : nowMillis + computeBackoffMs(attempts),
    };
    await store.put(updated);
    return updated;
  }

  /**
   * User-initiated retry of a dead letter: revive with a fresh attempt
   * window. Returns the revived entry, or null if it is not dead-lettered.
   */
  async retryDeadLetter(
    messageId: string,
    nowMillis: number,
  ): Promise<OutboxEntry | null> {
    const store = await this.getStore();
    const entry = (await store.getAll()).find((item) => item.messageId === messageId);
    if (!entry || !entry.isDead) return null;
    const revived: OutboxEntry = {
      ...entry,
      isDead: false,
      attempts: 0,
      nextAttemptAt: nowMillis,
      lastError: null,
    };
    await store.put(revived);
    return revived;
  }

  /**
   * Milliseconds until the next queued attempt for a conversation, or null
   * when nothing is pending. Used to schedule the next drain wake-up.
   */
  async nextDueInMs(conversationId: string, nowMillis: number): Promise<number | null> {
    const store = await this.getStore();
    const pending = (await store.getAll()).filter(
      (entry) => !entry.isDead && entry.conversationId === conversationId,
    );
    if (pending.length === 0) return null;
    const earliest = Math.min(...pending.map((entry) => entry.nextAttemptAt));
    return Math.max(0, earliest - nowMillis);
  }

  async pendingCount(conversationId?: string): Promise<number> {
    const store = await this.getStore();
    return (await store.getAll()).filter(
      (entry) =>
        !entry.isDead &&
        (conversationId === undefined || entry.conversationId === conversationId),
    ).length;
  }
}

/** Shared queue instance for the chat UI. */
export const chatOutbox = new ChatOutbox();
