import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { mkdirSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

test(
  'Windows startup settings round-trip real task definitions with in-memory writes',
  { skip: process.platform !== 'win32' },
  () => {
    mkdirSync('test-results/native-startup', { recursive: true });
    const output = path.resolve('test-results/native-startup/test.exe');
    const env = { ...process.env };
    delete env.LIB;
    execFileSync(
      path.join(process.env.SystemRoot, 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'),
      [
        '/nologo',
        '/target:exe',
        '/platform:x64',
        '/warnaserror+',
        '/r:Microsoft.CSharp.dll',
        `/out:${output}`,
        ...['native/windows/Win32.cs', 'native/windows/Startup.cs', 'tests/native-startup.cs'].map((file) =>
          path.resolve(file),
        ),
      ],
      { env, windowsHide: true, stdio: 'inherit' },
    );
    assert.match(execFileSync(output, { encoding: 'utf8', windowsHide: true }), /passed/);
  },
);
