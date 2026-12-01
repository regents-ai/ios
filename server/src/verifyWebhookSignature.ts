import crypto from 'crypto';

import { summarizeErrorLog } from './security.js';

interface SignatureComponents {
  timestamp: string;
  headerNames: string[];
  signature: string;
}

function parseSignatureHeader(signatureHeader: string): SignatureComponents | null {
  try {
    const parts = signatureHeader.split(',');
    const components: Partial<SignatureComponents> = {
      headerNames: [],
    };

    for (const part of parts) {
      const [key, value] = part.split('=');
      if (!value) continue;

      if (key === 't') {
        components.timestamp = value;
      } else if (key === 'h') {
        components.headerNames = value.split(' ');
      } else if (key === 'v1') {
        components.signature = value;
      }
    }

    if (!components.timestamp || !components.signature) {
      return null;
    }

    return components as SignatureComponents;
  } catch (error) {
    console.error('❌ [WEBHOOK] Error parsing signature header:', summarizeErrorLog(error));
    return null;
  }
}

function constructSignedPayload(
  timestamp: string,
  headerNames: string[],
  headers: Record<string, string | string[] | undefined>,
  rawBody: string,
): string {
  const parts = [timestamp, headerNames.join(' ')];
  const headerValues: string[] = [];

  for (const headerName of headerNames) {
    const headerValue = headers[headerName.toLowerCase()];
    if (headerValue) {
      const value = Array.isArray(headerValue) ? headerValue[0] : headerValue;
      if (typeof value === 'string') {
        headerValues.push(value);
      }
    }
  }

  parts.push(headerValues.join('.'));
  parts.push(rawBody);
  return parts.join('.');
}

export function verifyWebhookSignature(
  signatureHeader: string,
  headers: Record<string, string | string[] | undefined>,
  rawBody: string,
  secret: string,
  maxAge: number = 300,
): boolean {
  try {
    const components = parseSignatureHeader(signatureHeader);
    if (!components || !/^\d+$/.test(components.timestamp) || !/^[0-9a-fA-F]+$/.test(components.signature)) {
      console.error('❌ [WEBHOOK] Invalid signature header format');
      return false;
    }

    const webhookTimestamp = Number.parseInt(components.timestamp, 10);
    if (!Number.isFinite(webhookTimestamp)) {
      return false;
    }

    const currentTimestamp = Math.floor(Date.now() / 1000);
    const age = currentTimestamp - webhookTimestamp;

    if (age > maxAge || age < -60) {
      console.error('❌ [WEBHOOK] Webhook timestamp out of replay window:', { age, maxAge });
      return false;
    }

    const signedPayload = constructSignedPayload(
      components.timestamp,
      components.headerNames,
      headers,
      rawBody,
    );

    const expectedSignature = crypto
      .createHmac('sha256', secret)
      .update(signedPayload)
      .digest('hex');

    const receivedBytes = Buffer.from(components.signature, 'hex');
    const expectedBytes = Buffer.from(expectedSignature, 'hex');
    if (receivedBytes.length !== expectedBytes.length) {
      return false;
    }

    return crypto.timingSafeEqual(receivedBytes, expectedBytes);
  } catch (error) {
    console.error('❌ [WEBHOOK] Signature verification error:', summarizeErrorLog(error));
    return false;
  }
}
