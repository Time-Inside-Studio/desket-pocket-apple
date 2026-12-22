// Serve only the disposable Swift test profile, on a random loopback port.
import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { realpathSync } from 'node:fs';

const runtime = createRequire(resolve(process.argv[2], 'dist/runtime/platform/pocket-sync.cjs'));
const { SettingsRepository } = runtime('./settings-repository.cjs');
const { createPocketSync } = runtime('./pocket-sync.cjs');
const repo = new SettingsRepository(realpathSync(process.argv[3]), {
  library: { view: () => ({ items: [] }) },
  safeStorage: { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s), decryptString: (b: Buffer) => b.toString() },
});
const sync = createPocketSync(repo, () => {}, { addresses: () => ['127.0.0.1'], local: (ip: string) => ip === '127.0.0.1', port: 0 });
try {
  const state = await sync.command('pocket-invite', {});
  console.log(state.invite);
  for await (const line of console) {
    if (line === 'move') {
      sync.stop();
      const next = await sync.command('pocket-start', {});
      console.log(next.endpoints[0]);
    } else if (line === 'status') {
      const status = sync.summary();
      console.log(JSON.stringify({ count: status.totalCount, platform: status.peers[0]?.platform, online: status.onlineCount, realtime: status.realtime }));
    } else break;
  }
} finally { sync.stop(); }
