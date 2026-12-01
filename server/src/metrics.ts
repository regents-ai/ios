/**
 * Prometheus metrics for the mobile backend, served at GET /metrics on its own
 * private port (`metricsApp`, METRICS_PORT) and scraped there by Fly managed
 * Prometheus (fly.toml [metrics]). The public port does not serve them.
 *
 * Label discipline: every label is BOUNDED — HTTP method, the Express route
 * pattern (never the raw URL), the status class ("2xx"/"4xx"/"5xx"), and
 * result ("ok"/"failed"). Never put user ids, wallet addresses, device
 * tokens, or transaction hashes in labels.
 */
import express, { type NextFunction, type Request, type Response } from 'express';
import { collectDefaultMetrics, Counter, Histogram, Registry } from 'prom-client';

export const metricsRegistry = new Registry();

collectDefaultMetrics({ register: metricsRegistry });

export const httpRequestDurationSeconds = new Histogram({
  name: 'http_request_duration_seconds',
  help: 'HTTP request duration in seconds by method, Express route pattern, and status class.',
  labelNames: ['method', 'route', 'status_code'],
  registers: [metricsRegistry],
});

export const mobileWalletOpenedTotal = new Counter({
  name: 'mobile_wallet_opened_total',
  help: 'Wallet sessions opened via Coinbase custom sign-in token issuance.',
  registers: [metricsRegistry],
});

export const mobileBuyTotal = new Counter({
  name: 'mobile_buy_total',
  help: 'Onramp buy settlements observed from verified Coinbase transaction webhooks.',
  labelNames: ['result'],
  registers: [metricsRegistry],
});

export const mobilePushRegistrationsTotal = new Counter({
  name: 'mobile_push_registrations_total',
  help: 'Push tokens registered and stored for signed-in users.',
  registers: [metricsRegistry],
});

export function statusClass(statusCode: number) {
  return `${Math.floor(statusCode / 100)}xx`;
}

export function createHttpMetricsMiddleware() {
  return (req: Request, res: Response, next: NextFunction) => {
    const endTimer = httpRequestDurationSeconds.startTimer();

    res.on('finish', () => {
      const routePath = req.route?.path;
      const route = typeof routePath === 'string' ? `${req.baseUrl || ''}${routePath}` : 'unmatched';

      endTimer({
        method: req.method,
        route,
        status_code: statusClass(res.statusCode),
      });
    });

    next();
  };
}

export function recordTransactionWebhookOutcome(eventType: string) {
  switch (eventType) {
    case 'onramp.transaction.success':
      mobileBuyTotal.inc({ result: 'ok' });
      break;
    case 'onramp.transaction.failed':
      mobileBuyTotal.inc({ result: 'failed' });
      break;
  }
}

export async function metricsHandler(req: Request, res: Response) {
  const requiredToken = process.env.METRICS_BEARER_TOKEN?.trim();
  if (requiredToken && req.headers.authorization !== `Bearer ${requiredToken}`) {
    res.status(401).json({ error: { code: 'Unauthorized', message: 'Metrics authorization required.' } });
    return;
  }
  res.setHeader('Content-Type', metricsRegistry.contentType);
  res.end(await metricsRegistry.metrics());
}

/** The private metrics server: GET /metrics only, every other path 404. */
export const metricsApp = express();
metricsApp.get('/metrics', metricsHandler);

export function resetMetricsForTests() {
  metricsRegistry.resetMetrics();
}
