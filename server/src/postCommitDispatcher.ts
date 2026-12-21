import { summarizeErrorLog } from './security.js';

export type PostCommitDispatcherOptions = {
  maxInFlight?: number;
  maxQueued?: number;
};

export type PostCommitDispatcherStats = {
  active: number;
  queued: number;
  dropped: number;
  completed: number;
  failed: number;
};

type QueuedJob = {
  label: string;
  task: () => Promise<void>;
};

const DEFAULT_MAX_IN_FLIGHT = 32;
const DEFAULT_MAX_QUEUED = 256;

/**
 * Bounded, gracefully-drained non-blocking dispatcher for post-commit side
 * effects (such as APNs/FCM push notifications after durable Redis commits).
 *
 * Enqueueing never blocks the HTTP response path, excess bursts are shed
 * cleanly instead of growing memory unboundedly, and `drain()` waits for all
 * accepted jobs to complete before Redis/APNs shutdown on SIGTERM.
 */
export function createPostCommitDispatcher(options?: PostCommitDispatcherOptions) {
  const maxInFlight = Math.max(1, options?.maxInFlight ?? DEFAULT_MAX_IN_FLIGHT);
  const maxQueued = Math.max(1, options?.maxQueued ?? DEFAULT_MAX_QUEUED);

  const queue: QueuedJob[] = [];
  let active = 0;
  let dropped = 0;
  let completed = 0;
  let failed = 0;
  let closed = false;
  const drainWaiters: Array<() => void> = [];

  function notifyIdleIfDone() {
    if (active === 0 && queue.length === 0) {
      while (drainWaiters.length > 0) {
        drainWaiters.shift()?.();
      }
    }
  }

  function pump() {
    while (active < maxInFlight && queue.length > 0) {
      const job = queue.shift()!;
      active += 1;
      void Promise.resolve()
        .then(() => job.task())
        .then(() => {
          completed += 1;
        })
        .catch((error: unknown) => {
          failed += 1;
          console.error(`❌ [POST-COMMIT] ${job.label} failed:`, summarizeErrorLog(error));
        })
        .finally(() => {
          active -= 1;
          pump();
          notifyIdleIfDone();
        });
    }
  }

  function enqueue(label: string, task: () => Promise<void>): boolean {
    if (closed) {
      dropped += 1;
      console.warn(`⚠️ [POST-COMMIT] Shedding ${label} during shutdown`);
      return false;
    }
    if (active >= maxInFlight && queue.length >= maxQueued) {
      dropped += 1;
      console.warn(`⚠️ [POST-COMMIT] Queue full (${maxQueued}); shedding ${label}`);
      return false;
    }
    queue.push({ label, task });
    pump();
    return true;
  }

  async function drain(timeoutMs = 10_000): Promise<boolean> {
    closed = true;
    if (active === 0 && queue.length === 0) {
      return true;
    }
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      return await Promise.race([
        new Promise<boolean>((resolve) => {
          drainWaiters.push(() => resolve(true));
        }),
        new Promise<boolean>((resolve) => {
          timer = setTimeout(() => resolve(false), timeoutMs);
          timer.unref?.();
        }),
      ]);
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  function stats(): PostCommitDispatcherStats {
    return { active, queued: queue.length, dropped, completed, failed };
  }

  return { enqueue, drain, stats };
}

export type PostCommitDispatcher = ReturnType<typeof createPostCommitDispatcher>;
