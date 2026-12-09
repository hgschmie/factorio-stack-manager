import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'fsm build '));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, 'scripts'));
  const script = join(dir, 'scripts/build-images.sh');
  copyFileSync(new URL('./build-images.sh', import.meta.url), script);
  writeFileSync(join(dir, '.patched-version'), '2.3.2-patched-7\n');
  const log = join(dir, 'docker-args');
  writeFileSync(join(dir, 'docker'), `#!/bin/sh
if [ "$1" = version ]; then echo linux/arm64; exit 0; fi
printf '%s\\n' "$@" > "$DOCKER_ARGS"
printf 'OCI archive'
exit "$BUILD_EXIT"
`, { mode: 0o755 });
  function run(args, code = 0) {
    const result = spawnSync(script, args, {
      cwd: tmpdir(), encoding: 'utf8',
      env: { ...process.env, PATH: dir + ':' + process.env.PATH, BUILDX_BUILDER: 'test-builder',
        DOCKER_ARGS: log, BUILD_EXIT: String(code) },
    });
    return result.status;
  }
  return { dir, run, args: () => readFileSync(log, 'utf8').trimEnd().split('\n') };
}

test('local builds export both platforms and keep the last complete archive on failure', (t) => {
  const { dir, run, args } = fixture(t);
  assert.equal(run([]), 0);
  assert.deepEqual(args(), ['buildx', 'build', '--builder', 'test-builder', '--platform',
    'linux/amd64,linux/arm64', '--build-arg', 'APP_VERSION=2.3.2-patched-7', '--label',
    'org.opencontainers.image.version=2.3.2-patched-7', '--tag', 'factorio-stack-manager:2.3.2-patched-7',
    '--output', 'type=oci,dest=-', dir]);
  const filename = 'factorio-stack-manager-2.3.2-patched-7.oci.tar';
  const archive = join(dir, 'dist', filename);
  assert.equal(readFileSync(archive, 'utf8'), 'OCI archive');
  writeFileSync(archive, 'previous build');
  assert.equal(run([], 7), 7);
  assert.deepEqual(readdirSync(join(dir, 'dist')), [filename]);
  assert.equal(readFileSync(archive, 'utf8'), 'previous build');
});

test('host builds load the numbered image for the Docker server architecture', (t) => {
  const { dir, run, args } = fixture(t);
  assert.equal(run(['--load']), 0);
  assert.deepEqual(args(), ['buildx', 'build', '--builder', 'test-builder', '--platform',
    'linux/arm64', '--build-arg', 'APP_VERSION=2.3.2-patched-7', '--label',
    'org.opencontainers.image.version=2.3.2-patched-7', '--tag', 'factorio-stack-manager:2.3.2-patched-7',
    '--load', dir]);
  writeFileSync(join(dir, '.patched-version'), '2.3.2-patched-0\n');
  assert.notEqual(run(['--load']), 0);
});

test('publishing tags only the requested version unless release aliases are selected', (t) => {
  const { run, args } = fixture(t);
  const repo = 'localhost:5000/fork/manager';
  const command = ['2.3.2', '--push', repo];
  const tags = () => args().filter((_, i, all) => all[i - 1] === '--tag');
  assert.equal(run(command), 0);
  assert.ok(args().includes('--push'));
  assert.deepEqual(tags(), [repo + ':2.3.2']);
  assert.equal(run([...command, '--release-aliases']), 0);
  assert.deepEqual(tags(), ['2.3.2', '2.3', '2', 'latest'].map(tag => repo + ':' + tag));
  assert.notEqual(run(['--push', repo, '--release-aliases']), 0);
  assert.notEqual(run(['dev', '--push', repo, '--release-aliases']), 0);
  assert.notEqual(run(['2.3.2', '--release-aliases']), 0);
  assert.notEqual(run(['2.3.2', '--push']), 0);
  assert.notEqual(run(['2.3.2', '--push', repo + ':latest']), 0);
});
