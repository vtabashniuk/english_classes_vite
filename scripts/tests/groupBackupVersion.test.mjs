import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';

const root = new URL('../', import.meta.url);
const backup = readFileSync(new URL('backup-full-db.sh', root), 'utf8');
const verify = readFileSync(new URL('verify-full-backup.sh', root), 'utf8');
const jq = spawnSync('jq', ['--version'], { encoding: 'utf8' });

const versionFilter = (source) => {
  const match = source.match(/S07_MIGRATION_VERSION="\$\(jq -er '([^']+)'/);
  assert.ok(match, 'S0.7 version filter must exist');
  return match[1];
};
const threshold = (source) => {
  const match = source.match(/if \[\[ "\$S07_MIGRATION_VERSION" > "(\d{14})" \]\]; then/);
  assert.ok(match, 'S0.7 migration threshold must exist');
  return match[1];
};
const groupTables = (source) => {
  const match = source.match(/for group_table in ([\w ]+); do/);
  assert.ok(match, 'critical group table list must exist');
  return match[1].split(' ');
};
const expectedTables = [
  'lesson_groups', 'group_memberships', 'group_rate_versions', 'group_rate_tiers',
  'lesson_participants', 'student_lesson_reservations', 'group_settlement_revisions',
  'group_settlement_items', 'student_group_finance_references',
];

test('Backup V2 expects single metadata object, manifest object and the same nine group tables', () => {
  assert.match(versionFilter(backup), /^\.migration_history\.latest_version\b/);
  assert.match(versionFilter(verify), /^\.migrations\.latest_version\b/);
  assert.equal(threshold(backup), '20261227229999');
  assert.equal(threshold(verify), threshold(backup));
  assert.deepEqual(groupTables(backup), expectedTables);
  assert.deepEqual(groupTables(verify), expectedTables);
});

test('actual jq version filters accept old and new metadata and reject malformed input', {
  skip: jq.status !== 0 ? 'jq not installed (required by Backup V2)' : false,
}, () => {
  for (const [source, makeFixture] of [
    [backup, version => ({ migration_history: { latest_version: version } })],
    [verify, version => ({ migrations: { latest_version: version } })],
  ]) {
    const run = fixture => spawnSync('jq', ['-er', versionFilter(source)], {
      input: JSON.stringify(fixture), encoding: 'utf8',
    });
    for (const [version, needsGroupTables] of [
      ['20261122150000', false],
      ['20261227230000', true],
      ['20261227234000', true],
    ]) {
      const result = run(makeFixture(version));
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout.trim(), version);
      assert.equal(result.stdout.trim() > threshold(source), needsGroupTables);
    }
    for (const fixture of [
      {}, [], [makeFixture('20261227230000')], makeFixture(null),
      makeFixture('invalid'), makeFixture('20261227'),
    ]) {
      assert.notEqual(run(fixture).status, 0, 'invalid metadata must fail closed');
    }
  }
});
