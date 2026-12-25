// Bundle the pinned Three.js ESM pair for offline file previews without a server.
import {readFileSync, writeFileSync} from 'node:fs';
const read = name => readFileSync(name,'utf8');
const core = read('vendor/three.core.js').replace(/^export \{ /m,'return { ');
const webgl = read('vendor/three.module.js')
  .replace(/^import (.*) from '.\/three.core.js';/m,'const $1 = core;')
  .replace(/^export .* from '.\/three.core.js';/m,'')
  .replace(/^export \{ /m,'return { ...core, ');
const js = '(() => {\n"use strict";\nconst core=(()=>{\n'+core+'\n})();\nconst THREE=(()=>{\n'+webgl+'\n})();\n'+read('orbit.js').replace(/^import .*;/m,'')+'\n})();';
writeFileSync('vendor/orbit-offline.js',js);
