// 一键部署：先检查（语法 + local 上限 + 真实编译），通过后再复制到游戏目录并打 zip
// 用法：node tools/deploy.mjs
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const ROOT = path.resolve(import.meta.dirname, '..');
const GAME = 'C:\\Program Files (x86)\\World of Warcraft\\_forever_\\Interface\\AddOns\\AutoDeclineInvite';
const ZIP = 'C:\\Users\\eddy1\\Documents\\works\\AutoDeclineInvite.zip';
const FILES = ['AutoDeclineInvite.lua', 'AutoDeclineInvite.toc', 'GatherNodes.lua', '默认值说明.md'];

// 1) 检查（失败就不部署）
execFileSync(process.execPath, [path.join(ROOT, 'tools', 'check.mjs')], { stdio: 'inherit' });

// 2) 复制
for (const f of FILES) {
    const src = path.join(ROOT, f);
    if (!fs.existsSync(src)) continue;
    fs.copyFileSync(src, path.join(GAME, f));
    console.log('已同步 ' + f);
}

// 3) 打包
if (fs.existsSync(ZIP)) fs.rmSync(ZIP);
execFileSync('powershell', ['-NoProfile', '-Command',
    `Compress-Archive -Path '${ROOT}' -DestinationPath '${ZIP}' -CompressionLevel Optimal`], { stdio: 'inherit' });
console.log('zip: ' + fs.statSync(ZIP).size + ' 字节');
console.log('✔ 部署完成');
