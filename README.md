# 球门插件（AutoDeclineInvite）

魔兽世界私服 `_forever_` 用的综合助手插件，单文件 Lua 实现。

- 插件名：`AutoDeclineInvite`
- 版本：见 `AutoDeclineInvite.toc`
- 适配客户端：Interface `16001`（WoW Forever）
- 作者：eddy

## 功能

### 组队与邀请
- 自动拒绝组队邀请（可配自动接受战网好友 / 公会成员）
- 收到邀请时记录日志（谁邀的、什么职业、在哪张图），可查询明细
- 密语关键词自动邀请（默认 `123`）

### 通报
- 升级通报：本级用时、击杀数、金币收益
- 副本蓝装通报：`【球门通报】副本名 掉落装备名`
- 拾取记录与物品价值估算

### 职业辅助
- 猎人：
  - 强击光环缺失提醒
  - 宠物缺失提醒
  - 守护提醒（野兽 / 雄鹰 / 猎豹，按天赋自动选择）
  - 追踪提示（按目标生物类型提示该切换哪种追踪）
  - 猛禽舞监测：0~10 码距离条（黄=近战 / 红=5~8 码空隙 / 蓝=远程）+ 近战平砍进度条 + 平砍后"后退"提示
- 牧师：心灵之火 / 真言术：韧 / 神圣之灵 缺失提醒
- 提醒图标：只在需要时显示，就绪时隐藏；位置固定；支持 Alt+右键拖动

### 其他
- 声望经验条
- 自动补充弹药 / 法师施法材料 / 骑士印记
- 采集节点提醒（矿、草、鱼点）
- 小地图图标（左键开关、右键设置）

## 安装

1. 把整个 `AutoDeclineInvite` 文件夹放到：
   `World of Warcraft\_forever_\Interface\AddOns\AutoDeclineInvite\`
2. 重启游戏或 `/reload`
3. 右键小地图图标打开设置

## 文件说明

| 文件 | 说明 |
|---|---|
| `AutoDeclineInvite.lua` | 插件主文件（全部功能） |
| `AutoDeclineInvite.toc` | 插件清单 |
| `GatherNodes.lua` | 采集节点数据 |
| `Media/icon.tga` | 小地图图标 |
| `默认值说明.md` | 各设置项默认值与含义 |

## 常用命令

| 命令 | 说明 |
|---|---|
| `/adi` | 打开/关闭插件 |
| `/adi bufs` | 查看当前 BUFF 检测状态 |
| `/adi alertstate` | 查看提醒状态 |
| `/adi loothist` | 查看拾取历史 |
| `/adi why` | 查看追踪/提醒判断原因 |
| `/adi kills` | 查看击杀统计 |

## 开发须知（重要）

这个插件是**单文件 Lua**，主 chunk 最多 **200 个顶层 local**。超限会导致：

```
AutoDeclineInvite.lua:XXXX: main function has more than 200 local variables
```

**整个插件编译失败 → 游戏里插件完全消失（图标/设置/功能全没）**，而且语法检查发现不了。

所以每次修改后必须跑检查：

```bash
npm install          # 首次：安装 luaparse + fengari
node tools/check.mjs # 语法 + 顶层 local 计数 + 真实 Lua 编译
node tools/deploy.mjs# 检查通过后：同步到游戏目录并打包 zip
```

仓库已配置 `pre-commit` 钩子，提交前会自动跑 `tools/check.mjs`，超限直接拒绝提交。

新增功能时优先把状态挂到已有表上（如 `Tracking.*`、`AlertDiag.*`、`RaptorDance.*`），不要新增顶层 `local`。
