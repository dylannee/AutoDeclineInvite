// 一键部署：先检查（语法 + local 上限 + 真实编译），通过后再复制到游戏目录并打 zip
// 用法：node tools/deploy.mjs
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const ROOT = path.resolve(import.meta.dirname, '..');
const GAME = 'C:\\Program Files (x86)\\World of Warcraft\\_forever_\\Interface\\AddOns\\AutoDeclineInvite';
const ZIP = 'C:\\Users\\eddy1\\Documents\\works\\AutoDeclineInvite.zip';
// 只打包插件本体：lua / toc / 数据 / 图标 / 说明
const FILES = ['AutoDeclineInvite.lua', 'AutoDeclineInvite.toc', 'GatherNodes.lua', '默认值说明.md', 'README.md'];
const DIRS = ['Media'];

// 1) 检查（失败就不部署）
execFileSync(process.execPath, [path.join(ROOT, 'tools', 'check.mjs')], { stdio: 'inherit' });

// 2) 复制到游戏目录
for (const f of FILES) {
    const src = path.join(ROOT, f);
    if (!fs.existsSync(src)) continue;
    fs.copyFileSync(src, path.join(GAME, f));
    console.log('已同步 ' + f);
}

// 3) 打包（只含插件本体，走临时目录，避免把 node_modules / .git 打进去）
const stage = fs.mkdtempSync(path.join(os.tmpdir(), 'adi-zip-'));
const pkg = path.join(stage, 'AutoDeclineInvite');
fs.mkdirSync(pkg);
for (const f of FILES) {
    const src = path.join(ROOT, f);
    if (fs.existsSync(src)) fs.copyFileSync(src, path.join(pkg, f));
}
for (const d of DIRS) {
    const src = path.join(ROOT, d);
    if (fs.existsSync(src)) fs.cpSync(src, path.join(pkg, d), { recursive: true });
}
if (fs.existsSync(ZIP)) fs.rmSync(ZIP);
execFileSync('powershell', ['-NoProfile', '-Command',
    `Compress-Archive -Path '${pkg}' -DestinationPath '${ZIP}' -CompressionLevel Optimal`], { stdio: 'inherit' });
fs.rmSync(stage, { recursive: true, force: true });
console.log('zip: ' + fs.statSync(ZIP).size + ' 字节（只含插件本体）');

// 4) 同时放一份到仓库 dist/，随每次提交一起上传
const distDir = path.join(ROOT, 'dist');
fs.mkdirSync(distDir, { recursive: true });
const distZip = path.join(distDir, 'AutoDeclineInvite.zip');
fs.copyFileSync(ZIP, distZip);
console.log('已更新仓库内安装包: dist/AutoDeclineInvite.zip（' + fs.statSync(distZip).size + ' 字节）');
console.log('✔ 部署完成');

