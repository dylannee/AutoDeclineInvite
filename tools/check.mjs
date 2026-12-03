// 插件检查：语法 + 顶层 local 数量 + 真实 Lua 编译（200 上限）
// 用法：node tools/check.mjs [文件路径]
import fs from 'node:fs';
import path from 'node:path';
import luaparse from 'luaparse';
import { lauxlib, lua, lualib, to_luastring, to_jsstring } from 'fengari';

const file = process.argv[2] || 'AutoDeclineInvite.lua';
const full = path.resolve(file);
if (!fs.existsSync(full)) {
    console.error('找不到文件: ' + full);
    process.exit(2);
}
const src = fs.readFileSync(full, 'utf8').replace(/^\uFEFF/, '');
let failed = false;

// 1) 语法
let ast;
try {
    ast = luaparse.parse(src, { luaVersion: '5.1', comments: false, scope: false, encodingMode: 'none' });
} catch (e) {
    console.error('✘ 语法错误: ' + e.message);
    process.exit(1);
}

// 2) 顶层 local 计数
let count = 0;
for (const n of ast.body) {
    if (n.type === 'LocalStatement') count += n.variables.length;
    else if (n.type === 'FunctionDeclaration' && n.isLocal) count += 1;
}
const SOFT_LIMIT = 196;   // 硬上限 200，留 4 个余量
console.log('顶层 local: ' + count + ' / 200（软限 ' + SOFT_LIMIT + '）');
if (count > SOFT_LIMIT) {
    console.error('✘ 顶层 local 超过软限，请先合并/清理再提交');
    failed = true;
}

// 3) 真实 Lua 编译（这一项才能抓到 "more than 200 local variables"）
const L = lauxlib.luaL_newstate();
lualib.luaL_openlibs(L);
const st = lauxlib.luaL_loadfile(L, to_luastring(full));
if (st !== lua.LUA_OK) {
    console.error('✘ 编译失败: ' + to_jsstring(lua.lua_tostring(L, -1)));
    failed = true;
} else {
    console.log('✔ 编译通过（local 未超 Lua 上限）');
}

if (failed) process.exit(1);
console.log('✔ 检查全部通过: ' + path.basename(full) + '（' + src.split('\n').length + ' 行）');
