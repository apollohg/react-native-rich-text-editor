#!/usr/bin/env node

import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const REPOSITORY_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const EXAMPLE_ANDROID_DIR = path.join(REPOSITORY_ROOT, 'example/android');
const EXAMPLE_PACKAGE = 'com.apollohg.nativeeditorexample';
const EXAMPLE_ACTIVITY = `${EXAMPLE_PACKAGE}/.MainActivity`;
const EXAMPLE_RELEASE_APK = path.join(
    EXAMPLE_ANDROID_DIR,
    'app/build/outputs/apk/release/app-release.apk'
);
const LIBRARY_CLASSES_JAR = path.join(
    REPOSITORY_ROOT,
    'android/build/intermediates/runtime_library_classes_jar/release/bundleLibRuntimeToJarRelease/classes.jar'
);
const PROFILE_OUTPUT = path.join(REPOSITORY_ROOT, 'android/src/main/baseline-prof.txt');
const DEVICE_PROFILE_DUMP = `/data/misc/profman/${EXAMPLE_PACKAGE}-primary.prof.txt`;
const DEVICE_UI_DUMP = '/data/local/tmp/baseline-profile-ui.xml';
const DEVICE_SERIAL_VARIABLES = ['ANDROID_SERIAL', 'ANDROID_DEVICE_ID'];
const ADB_DEVICES_HEADER_LINES = 1;
const ADB_READY_STATE = 'device';
const PACKAGE_LIST_PREFIX = 'package:';
const EXTERNAL_PROFILE_PREFIXES = ['Lcom/sun/jna/'];
const METHOD_RULE_FLAGS = 'HSP';
const ALL_METHODS_RULE = '->**(**)**';
const DOCUMENT_DESCRIPTION = 'Document';
const SPACE_KEY = 'Space';
const DELETE_KEY = 'Delete';
const ENTER_KEY = 'Enter';
const BOLD_BUTTON = 'Bold';
const DELETE_KEY_CODE = 'KEYCODE_DEL';
const CARET_LEFT_KEY_CODE = 'KEYCODE_DPAD_LEFT';
const CARET_RIGHT_KEY_CODE = 'KEYCODE_DPAD_RIGHT';
const TYPED_WORDS = ['native', 'editor', 'typing', 'latency'];
const KEY_EVENT_TEXT = 'profiled%stext';
const DRIVE_ROUNDS = 4;
const SELECTION_STEPS = 2;
const DELETED_CHARACTERS = 8;
const DOCUMENT_TAP_INSET = 60;
const DOCUMENT_FIRST_LINE_OFFSET = 120;
const UI_POLL_ATTEMPTS = 30;
const UI_POLL_INTERVAL_MS = 500;
const UI_NODE_PATTERN =
    /content-desc="([^"]+)"[^>]*clickable="true"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/g;
const NATIVE_ARTIFACT_CHECK =
    'source scripts/require-native-artifacts.sh && require_native_artifacts android';
const GRADLE_ARGUMENTS = [
    'app:assembleRelease',
    '-Pandroid.enableMinifyInReleaseBuilds=false',
    '-Pandroid.enableShrinkResourcesInReleaseBuilds=false',
];

function run(command, args, options = {}) {
    return execFileSync(command, args, {
        cwd: REPOSITORY_ROOT,
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'inherit'],
        ...options,
    });
}

function attachedDeviceSerials() {
    return run('adb', ['devices'])
        .split('\n')
        .slice(ADB_DEVICES_HEADER_LINES)
        .map((line) => line.trim().split('\t'))
        .filter(([serial, state]) => serial && state === ADB_READY_STATE)
        .map(([serial]) => serial);
}

function resolveDeviceSerial() {
    const attachedSerials = attachedDeviceSerials();
    const requestedSerial = DEVICE_SERIAL_VARIABLES.map((name) => process.env[name]).find(Boolean);
    if (requestedSerial) {
        if (!attachedSerials.includes(requestedSerial)) {
            throw new Error(
                `Device ${requestedSerial} is not attached in adb state "${ADB_READY_STATE}".`
            );
        }
        return requestedSerial;
    }
    if (attachedSerials.length === 0) {
        throw new Error('Start an Android emulator or connect a device, then rerun this command.');
    }
    if (attachedSerials.length > 1) {
        throw new Error(
            `More than one device is attached (${attachedSerials.join(', ')}). ` +
                `Set ${DEVICE_SERIAL_VARIABLES[0]} to the serial to profile on.`
        );
    }
    return attachedSerials[0];
}

function adb(...args) {
    return run('adb', ['-s', DEVICE_SERIAL, ...args]);
}

function isExampleInstalled() {
    return adb('shell', 'pm', 'list', 'packages', EXAMPLE_PACKAGE)
        .split('\n')
        .some((line) => line.trim() === `${PACKAGE_LIST_PREFIX}${EXAMPLE_PACKAGE}`);
}

function installExampleFromCleanState() {
    if (isExampleInstalled()) {
        adb('uninstall', EXAMPLE_PACKAGE);
    }
    adb('install', EXAMPLE_RELEASE_APK);
}

function buildExampleRelease() {
    run('bash', ['-c', NATIVE_ARTIFACT_CHECK], { stdio: 'inherit' });
    run('npm', ['run', 'prebuild:example:android'], { stdio: 'inherit' });
    run('bash', ['../../scripts/gradle-java-home.sh', './gradlew', ...GRADLE_ARGUMENTS], {
        cwd: EXAMPLE_ANDROID_DIR,
        stdio: 'inherit',
    });
}

function readUiNodes() {
    adb('shell', 'uiautomator', 'dump', '--windows', DEVICE_UI_DUMP);
    const xml = adb('shell', 'cat', DEVICE_UI_DUMP);
    const nodes = new Map();
    for (const match of xml.matchAll(UI_NODE_PATTERN)) {
        const [, description, left, top, right, bottom] = match;
        if (!nodes.has(description)) {
            nodes.set(description, {
                left: Number(left),
                top: Number(top),
                right: Number(right),
                bottom: Number(bottom),
            });
        }
    }
    return nodes;
}

async function waitForUiNodes(requiredDescriptions) {
    for (let attempt = 0; attempt < UI_POLL_ATTEMPTS; attempt += 1) {
        const nodes = readUiNodes();
        if (requiredDescriptions.every((description) => nodes.has(description))) {
            return nodes;
        }
        await delay(UI_POLL_INTERVAL_MS);
    }
    throw new Error(`UI never showed: ${requiredDescriptions.join(', ')}`);
}

function tapPoint(x, y) {
    adb('shell', 'input', 'tap', String(x), String(y));
}

function tapNode(nodes, description) {
    const node = nodes.get(description);
    if (!node) {
        throw new Error(`UI node is missing: ${description}`);
    }
    tapPoint(Math.round((node.left + node.right) / 2), Math.round((node.top + node.bottom) / 2));
}

function typeWithSoftKeyboard(nodes, word) {
    for (const character of word) {
        tapNode(nodes, character);
    }
    tapNode(nodes, SPACE_KEY);
}

function pressKey(keyCode, count) {
    adb('shell', 'input', 'keyevent', ...Array(count).fill(keyCode));
}

async function driveEditor() {
    adb('shell', 'am', 'force-stop', EXAMPLE_PACKAGE);
    adb('shell', 'cmd', 'package', 'compile', '--reset', EXAMPLE_PACKAGE);
    adb('shell', 'am', 'start', '-W', '-n', EXAMPLE_ACTIVITY);
    const documentNode = (await waitForUiNodes([DOCUMENT_DESCRIPTION])).get(DOCUMENT_DESCRIPTION);
    tapPoint(
        documentNode.right - DOCUMENT_TAP_INSET,
        documentNode.top + DOCUMENT_FIRST_LINE_OFFSET
    );
    const typedCharacters = [...new Set(TYPED_WORDS.join(''))];
    const nodes = await waitForUiNodes([
        SPACE_KEY,
        DELETE_KEY,
        ENTER_KEY,
        BOLD_BUTTON,
        ...typedCharacters,
    ]);

    for (let round = 0; round < DRIVE_ROUNDS; round += 1) {
        for (const word of TYPED_WORDS) {
            typeWithSoftKeyboard(nodes, word);
        }
        tapNode(nodes, ENTER_KEY);
        adb('shell', 'input', 'text', KEY_EVENT_TEXT);
        pressKey(DELETE_KEY_CODE, 1);
        tapNode(nodes, BOLD_BUTTON);
        typeWithSoftKeyboard(nodes, TYPED_WORDS[round % TYPED_WORDS.length]);
        tapNode(nodes, BOLD_BUTTON);
        pressKey(CARET_LEFT_KEY_CODE, SELECTION_STEPS);
        pressKey(CARET_RIGHT_KEY_CODE, SELECTION_STEPS);
        for (let index = 0; index < DELETED_CHARACTERS; index += 1) {
            tapNode(nodes, DELETE_KEY);
        }
    }
}

function dumpDeviceProfile(workDirectory) {
    adb('shell', 'pm', 'dump-profiles', '--dump-classes-and-methods', EXAMPLE_PACKAGE);
    const localDump = path.join(workDirectory, 'device-profile.txt');
    adb('pull', DEVICE_PROFILE_DUMP, localDump);
    return readFileSync(localDump, 'utf8');
}

function libraryClassDescriptors() {
    return new Set(
        run('unzip', ['-Z1', LIBRARY_CLASSES_JAR])
            .split('\n')
            .filter((entry) => entry.endsWith('.class'))
            .map((entry) => `L${entry.slice(0, -'.class'.length)};`)
    );
}

function baselineRules(deviceProfile, libraryClasses) {
    const loadedClasses = new Set();
    const executedClasses = new Set();
    for (const line of deviceProfile.split('\n')) {
        const match = /^[HSP]*(L[^;]+;)(->)?/.exec(line.trim());
        if (!match) {
            continue;
        }
        const [, descriptor, method] = match;
        const inLibrary =
            libraryClasses.has(descriptor) ||
            EXTERNAL_PROFILE_PREFIXES.some((prefix) => descriptor.startsWith(prefix));
        if (!inLibrary) {
            continue;
        }
        loadedClasses.add(descriptor);
        if (method) {
            executedClasses.add(descriptor);
        }
    }
    return [
        ...loadedClasses,
        ...[...executedClasses].map(
            (descriptor) => `${METHOD_RULE_FLAGS}${descriptor}${ALL_METHODS_RULE}`
        ),
    ].sort();
}

async function main() {
    buildExampleRelease();
    installExampleFromCleanState();
    const workDirectory = mkdtempSync(path.join(tmpdir(), 'baseline-profile-'));
    try {
        await driveEditor();
        const rules = baselineRules(dumpDeviceProfile(workDirectory), libraryClassDescriptors());
        writeFileSync(PROFILE_OUTPUT, `${rules.join('\n')}\n`);
        const outputPath = path.relative(REPOSITORY_ROOT, PROFILE_OUTPUT);
        console.log(`Wrote ${rules.length} rules to ${outputPath}`);
    } finally {
        adb('shell', 'rm', '-f', DEVICE_PROFILE_DUMP, DEVICE_UI_DUMP);
        rmSync(workDirectory, { recursive: true, force: true });
    }
}

const DEVICE_SERIAL = resolveDeviceSerial();
await main();
