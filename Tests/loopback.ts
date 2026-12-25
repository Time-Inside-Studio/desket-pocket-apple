// Serve only the disposable Swift test profile, on a random loopback port.
import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { realpathSync } from 'node:fs';
import { createHash } from 'node:crypto';

const runtime = createRequire(resolve(process.argv[2], 'dist/runtime/platform/pocket-sync.cjs'));
const { SettingsRepository } = runtime('./settings-repository.cjs');
const { createPocketSync } = runtime('./pocket-sync.cjs');
const { extract } = runtime('./package-archive.cjs');
const { createPocketResources } = runtime('./pocket-resources.cjs');
const archives = await Promise.all(process.argv.slice(4).map(async (file, index) => {
  const folder = resolve(realpathSync(process.argv[3]), 'fixture-' + index);
  const checked = await extract(realpathSync(file), folder, { reviewKeys: new Map() });
  const bytes = Buffer.from(await Bun.file(file).arrayBuffer());
  return { checked, folder, item: { type: checked.manifest.packageType, id: checked.manifest.packageId,
    version: checked.manifest.version, hash: checked.contentHash }, bytes,
    sha: createHash('sha256').update(bytes).digest('hex') };
}));
const objects = createPocketResources({ packageService: { registry: {
  state: { records: archives.map(value => value.checked) }, load() {},
  objectRoot: (hash: string) => archives.find(value => value.item.hash === hash)!.folder,
} } });
const resources = {
  handleObject: objects.handleObject,
  async handle(_route: string, input: any, enabled: string[]) {
    if (input.op === 'plan') return objects.handle(_route, input, enabled);
    const available = archives.filter(({ item }) => enabled.includes(item.type === 'character' ? 'characters' : 'collections')
      && input.categories.includes(item.type === 'character' ? 'characters' : 'collections'));
    if (input.op === 'list') {
      const index = input.offset, value = available[index];
      return value ? { revision: 'test-revision', item: value.item, next: index + 1 } : { revision: 'test-revision' };
    }
    if (input.op === 'download') {
      const value = available.find(({ item }) => item.hash === input.hash);
      if (!value) throw Error('Missing fixture');
      return { id: value.item.hash, size: value.bytes.length, archiveSha256: value.sha, stream: false };
    }
    if (input.op === 'read') {
      const value = available.find(({ item }) => item.hash === input.id);
      if (!value) throw Error('Missing fixture');
      return { data: value.bytes.subarray(input.offset, input.offset + 512 * 1024).toString('base64') };
    }
    if (input.op === 'release') return { ok: true };
    throw Error('Unexpected fixture request');
  },
  stop() {},
};
const repo = new SettingsRepository(realpathSync(process.argv[3]), {
  library: { view: () => ({ items: [] }) },
  safeStorage: { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s), decryptString: (b: Buffer) => b.toString() },
});
const sync = createPocketSync(repo, () => {}, { addresses: () => ['127.0.0.1'], local: (ip: string) => ip === '127.0.0.1', port: 0 }, { resources });
try {
  await sync.command('pocket-options', { scopes: ['model', 'characters', 'collections'], automatic: true });
  const state = await sync.command('pocket-invite', {});
  console.log(state.invite);
  for await (const line of console) {
    if (line === 'move') {
      sync.stop();
      const next = await sync.command('pocket-start', {});
      console.log(next.endpoints[0]);
    } else if (line === 'change') {
      sync.changed('model');
      console.log('queued');
    } else if (line === 'status') {
      const status = sync.summary();
      console.log(JSON.stringify({ count: status.totalCount, platform: status.peers[0]?.platform, online: status.onlineCount, realtime: status.realtime }));
    } else break;
  }
} finally { sync.stop(); objects.stop(); }
