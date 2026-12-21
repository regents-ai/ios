import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const srcDir = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(srcDir, '..', '..');

function extractOpenApiOperations(yamlText: string): string[] {
  const ops: string[] = [];
  let inPaths = false;
  let currentPath: string | null = null;

  for (const rawLine of yamlText.split('\n')) {
    if (/^paths:\s*$/.test(rawLine)) {
      inPaths = true;
      continue;
    }
    if (inPaths && /^[a-zA-Z]/.test(rawLine)) {
      break;
    }
    if (!inPaths) continue;

    const pathMatch = rawLine.match(/^  (\/[^:\s]*):\s*$/);
    if (pathMatch) {
      currentPath = pathMatch[1]!;
      continue;
    }

    const methodMatch = rawLine.match(/^    (get|post|patch|put|delete):\s*$/);
    if (methodMatch && currentPath) {
      ops.push(`${methodMatch[1]!.toUpperCase()} ${currentPath}`);
    }
  }
  return ops.sort();
}

function extractExpressOperations(files: string[]): string[] {
  const ops: string[] = [];
  const pattern = /\b(?:app|router)\.(get|post|patch|put|delete)\(\s*['"]([^'"]+)['"]/g;
  for (const file of files) {
    const source = readFileSync(resolve(srcDir, file), 'utf8');
    for (const match of source.matchAll(pattern)) {
      const method = match[1]!.toUpperCase();
      const normalizedPath = match[2]!.replace(/:([a-zA-Z0-9_]+)/g, '{$1}');
      ops.push(`${method} ${normalizedPath}`);
    }
  }
  return ops.sort();
}

test('server Express routes match api-contract.openapiv3.yaml exactly', () => {
  const yamlText = readFileSync(resolve(repoRoot, 'api-contract.openapiv3.yaml'), 'utf8');
  const contractOps = extractOpenApiOperations(yamlText);
  const serverOps = extractExpressOperations([
    'createApp.ts',
    'mobileRoutes.ts',
    'routes/balances.ts',
    'routes/mobileAccount.ts',
    'routes/mobileActivity.ts',
    'routes/mobileAgents.ts',
    'routes/onrampWebhook.ts',
    'routes/paymentRequests.ts',
    'routes/pushTokens.ts',
    'routes/qrAuth.ts',
    'routes/ramps.ts',
    'routes/spendPolicies.ts',
  ]);

  assert.equal(contractOps.length, 44);
  assert.deepEqual(serverOps, contractOps);
});
