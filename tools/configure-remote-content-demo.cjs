// Run only in a generated flutter/example host for the local debug fixture.
const fs = require('node:fs');
const gradle = 'android/app/build.gradle.kts';
const manifest = 'android/app/src/debug/AndroidManifest.xml';
const build = fs.readFileSync(gradle, 'utf8');
const debug = fs.readFileSync(manifest, 'utf8');
if (!build.includes('applicationId = "com.example.advent_demo"') ||
    !debug.includes('android.permission.INTERNET') || !debug.includes('</manifest>')) {
  throw new Error('Expected a fresh generated Advent demo Android host.');
}
if (!build.includes('applicationIdSuffix = ".remotecontent"')) {
  fs.writeFileSync(gradle, build + '\nandroid { buildTypes.getByName("debug") { applicationIdSuffix = ".remotecontent" } }\n');
}
if (!debug.includes('android:usesCleartextTraffic')) {
  fs.writeFileSync(manifest, debug.replace('</manifest>',
    '    <application android:usesCleartextTraffic="true" />\n</manifest>'));
}
