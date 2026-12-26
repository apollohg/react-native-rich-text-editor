const { execFileSync } = require('node:child_process');
const path = require('node:path');

// Keep React Native codegen enabled while Expo owns the SwiftPM package reference.
module.exports = function prepareEditorCore() {
    const script = path.join(__dirname, 'rust', 'expand-ios-xcframework.sh');
    execFileSync('bash', [script], { stdio: 'inherit' });
    return { watchPaths: [script, path.join(__dirname, 'rust', 'ios', 'EditorCore.xcframework.tar.xz')] };
};
