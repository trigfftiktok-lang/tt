'use strict';
const assert = require('node:assert/strict');
const prune = require('../scripts/prune_old_releases.cjs');

const digest = 'a'.repeat(64);
const assetName = '5013-3.2.10-unsigned.ipa';
const publishedAt = '2026-11-15T00:00:00Z';
const current = {
  id: 10, tag_name: 'v3.2.10', draft: false, prerelease: false, published_at: publishedAt,
  assets: [{ name: assetName, state: 'uploaded', size: 100, digest: 'sha256:' + digest }]
};
const release = (id, tag) => ({ id, tag_name: tag, draft: false, prerelease: false, published_at: publishedAt, assets: [] });
function mock(options = {}) {
  const deleted = [];
  const calls = [];
  const expectedCurrent = options.current || current;
  const error = new Error('injected API failure');
  const fail = name => { if (options.failAt === name) throw error; };
  const repos = {
    async getReleaseByTag(params) { calls.push('current'); fail('current'); assert.equal(params.tag, 'v3.2.10'); return { data: expectedCurrent }; },
    async getLatestRelease(params) { calls.push('latest'); fail('latest'); assert.deepEqual(params, { owner: 'owner', repo: 'repo' }); return { data: options.latest || expectedCurrent }; },
    listReleases() { throw new Error('Use paginate to list all releases'); },
    async deleteRelease(params) { calls.push('delete'); fail('delete'); deleted.push(params.release_id); },
  };
  const args = {
    github: {
      rest: { repos },
      async paginate(method, params) {
        calls.push('list'); fail('list');
        assert.equal(method, repos.listReleases);
        assert.deepEqual(params, { owner: 'owner', repo: 'repo', per_page: 100 });
        return options.releases || [expectedCurrent, release(9, 'v3.2.9')];
      },
    },
    context: { repo: { owner: 'owner', repo: 'repo' } },
    core: { info() {} }, tag: 'v3.2.10', assetName,
    expectedDigest: options.expectedDigest === undefined ? digest : options.expectedDigest,
  };
  return { args, calls, deleted, error };
}

let checks = 0;
async function refuses(options, message) {
  const m = mock(options);
  await assert.rejects(() => prune(m.args), /Cleanup refused/, message);
  assert.deepEqual(m.deleted, [], message + ': no destructive calls');
  checks += 1;
}

(async () => {
  const draft = { ...release(20, 'v3.2.8'), draft: true, published_at: null };
  const unknown = release(21, 'v2.1-worse-query');
  const sameVersion = release(22, 'v3.2.10');
  const unpublished = { ...release(23, 'v3.2.7'), published_at: null };
  const m = mock({ releases: [current, release(9, 'v3.2.9'), release(8, 'v3.2.8'), release(7, 'v2.99.100'), draft, unknown, sameVersion, unpublished] });
  const result = await prune(m.args);
  assert.deepEqual(result, { kept: 'v3.2.10', deleted: ['v3.2.9', 'v3.2.8', 'v2.99.100'] });
  assert.deepEqual(m.deleted, [9, 8, 7]);
  assert.deepEqual(m.calls, ['current', 'latest', 'list', 'delete', 'delete', 'delete']);
  checks += 1;

  await refuses({ current: { ...current, assets: [] } }, 'missing asset');
  await refuses({ current: { ...current, assets: [{ ...current.assets[0], size: 0 }] } }, 'empty asset');
  await refuses({ current: { ...current, assets: [{ ...current.assets[0], state: 'new' }] } }, 'unfinished upload');
  await refuses({ current: { ...current, draft: true } }, 'draft current release');
  await refuses({ current: { ...current, prerelease: true } }, 'prerelease current release');
  await refuses({ current: { ...current, published_at: null } }, 'unpublished current release');
  await refuses({ expectedDigest: 'b'.repeat(64) }, 'digest mismatch');
  await refuses({ expectedDigest: '' }, 'invalid expected digest');
  await refuses({ current: { ...current, assets: [{ ...current.assets[0], digest: undefined }] } }, 'missing API digest');
  await refuses({ latest: release(11, 'v3.2.11') }, 'not GitHub latest');
  await refuses({ releases: [current, release(9, 'v3.2.9'), release(11, 'v3.2.11')] }, 'newer release encountered after older candidate');
  await refuses({ releases: [current, { ...release(11, 'v3.2.11'), prerelease: true }] }, 'newer published semver prerelease');

  const withoutDigest = mock();
  delete withoutDigest.args.expectedDigest;
  await prune(withoutDigest.args);
  assert.deepEqual(withoutDigest.deleted, [9]);
  checks += 1;

  for (const stage of ['current', 'latest', 'list', 'delete']) {
    const api = mock({ failAt: stage });
    await assert.rejects(() => prune(api.args), error => error === api.error);
    assert.deepEqual(api.deleted, []);
    checks += 1;
  }
  const badTag = mock(); badTag.args.tag = 'v03.2.10';
  await assert.rejects(() => prune(badTag.args), /Cleanup refused/);
  assert.deepEqual(badTag.calls, []);
  checks += 1;
  console.log('PASS: release cleanup (' + checks + ' cases)');
})().catch(error => { console.error(error); process.exitCode = 1; });
