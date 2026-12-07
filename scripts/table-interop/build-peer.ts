import { buildRustPeer } from './peer-build.js';

process.exitCode = await buildRustPeer();
