'use strict';

// Intended for actions/github-script. Only release records/assets are deleted;
// tags and commits are deliberately untouched.
function parseStrictVersion(tag) {
  const match = /^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.exec(String(tag || ''));
  return match ? match.slice(1).map(BigInt) : null;
}

function compareVersions(left, right) {
  for (let index = 0; index < 3; index += 1) {
    if (left[index] !== right[index]) return left[index] > right[index] ? 1 : -1;
  }
  return 0;
}

function isPublished(release) {
  return release && release.draft === false && Boolean(release.published_at);
}

function normalizeDigest(value) {
  if (typeof value !== 'string') return null;
  const digest = value.trim().toLowerCase().replace(/^sha256:/, '');
  return /^[0-9a-f]{64}$/.test(digest) ? digest : null;
}

async function pruneOldReleases({ github, context, core, tag, assetName, expectedDigest }) {
  const currentVersion = parseStrictVersion(tag);
  if (!currentVersion) throw new Error('Cleanup refused: expected current tag vX.Y.Z.');
  if (!assetName) throw new Error('Cleanup refused: expected IPA asset name is missing.');
  const repo = context.repo;
  const current = (await github.rest.repos.getReleaseByTag({ ...repo, tag })).data;
  if (!isPublished(current) || current.prerelease !== false || current.tag_name !== tag) {
    throw new Error('Cleanup refused: the current release must be published, stable and match the expected tag.');
  }
  const asset = (current.assets || []).find(item => item.name === assetName);
  if (!asset || asset.state !== 'uploaded' || !Number.isFinite(asset.size) || asset.size <= 0) {
    throw new Error('Cleanup refused: the expected IPA asset has not finished uploading.');
  }
  if (expectedDigest !== undefined) {
    const digest = normalizeDigest(expectedDigest);
    if (!digest || normalizeDigest(asset.digest) !== digest) {
      throw new Error('Cleanup refused: the uploaded IPA SHA-256 does not match the build.');
    }
  }
  const latest = (await github.rest.repos.getLatestRelease(repo)).data;
  if (latest.id !== current.id) {
    throw new Error('Cleanup refused: the current release is not GitHub latest.');
  }
  const releases = await github.paginate(github.rest.repos.listReleases, { ...repo, per_page: 100 });
  const plan = [];
  for (const release of releases) {
    if (!isPublished(release) || release.id === current.id) continue;
    const version = parseStrictVersion(release.tag_name);
    if (!version) continue;
    const order = compareVersions(version, currentVersion);
    if (order > 0) {
      throw new Error('Cleanup refused: newer published release exists: ' + release.tag_name);
    }
    if (order < 0) plan.push(release);
  }
  // Complete all validation before the first destructive call. An old workflow
  // rerun may see latest temporarily pointing backward; the version check above
  // prevents that rerun from deleting a newer release.
  core.info('Validated ' + tag + '; removing ' + plan.length + ' older release(s). Tags are preserved.');
  for (const release of plan) {
    await github.rest.repos.deleteRelease({ ...repo, release_id: release.id });
    core.info('Removed release ' + release.tag_name);
  }
  return { kept: tag, deleted: plan.map(release => release.tag_name) };
}

module.exports = pruneOldReleases;
