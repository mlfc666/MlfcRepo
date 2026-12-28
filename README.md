# MlfcRepo

Mlfc 全部桌面/命令行工具的 Arch Linux 软件仓库，托管在 GitHub Pages 上。

往 `pacman.conf` 加一段，就能一条命令装齐：

```sh
sudo tee -a /etc/pacman.conf <<'EOF'

[mlfcrepo]
SigLevel = Optional TrustAll
Server = https://mlfc666.github.io/MlfcRepo/repo/$arch
EOF

sudo pacman -Sy
sudo pacman -S mlfc-workbench cannjudge gdut-cli clipocr vscpush gdut-course-grab pot cfr2-bin uuyc-kde-native quiet-md godwit echo-music
```

## 包含的软件

| 包名 | 说明 | 来源 |
|---|---|---|
| `mlfc-workbench` | 纯本地、纯 Go 的桌面工作台（密码库、待办、日记、服务监控） | 上游 release 的 Arch 包 |
| `cannjudge` | CANNJudge 命令行客户端 | 上游 release 的 Arch 包 |
| `gdut-cli` | 广东工业大学命令行工具 | 上游 release 的 Arch 包 |
| `clipocr` | 剪贴板图片 OCR 工具 | 上游 release 的 Arch 包 |
| `pot` | 划词翻译工具（WebKitGTK 4.1 分支） | 上游 release 的 Arch 包 |
| `vscpush` | VS Code Server 高速下载与远程推送 CLI | 用 `packages/vscpush` 重打包 |
| `gdut-course-grab` | 广东工业大学抢课工具（Tauri） | 用 `packages/gdut-course-grab` 重打包 |
| `cfr2-bin` | Cloudflare R2 / S3 / MinIO 桌面客户端（Tauri），命令 `cfr2`（避开 radare2 的 `r2`） | `mlfc666/r2` 从上游 .deb 重打包的 Arch 包 |
| `uuyc-kde-native` | 网易 UU 远程官方原生 Linux 客户端（`uuyc-bin`）的 KDE Plasma Wayland 兼容层 | 上游 release 的 Arch 包 |
| `quiet-md` | 本地优先的笔记编辑器与命令行客户端 | `mlfc666/quiet-md-builds` 上游 release 的 Arch 包 |
| `godwit` | 本地优先的邮件客户端 | `mlfc666/godwit-builds` 上游 release 的 Arch 包 |
| `echo-music` | EchoMusic：简约的第三方酷狗概念版音乐播放器 | `hoowhoami/EchoMusic` 上游 release 的 Arch 包 |

架构：`x86_64`、`aarch64`（`cfr2-bin`、`uuyc-kde-native` 只有 `x86_64`）。

## 自动更新

`.github/workflows/update.yml` 每天跑一次（也可在 Actions 页面手动触发）：

1. 读 `projects.tsv`，逐个查上游仓库的最新 release
2. 上游有 Arch 包的直接收进仓库；只有 tar.gz/deb 的用 `packages/<name>/PKGBUILD` 重打包
3. 重建 `repo/<arch>/mlfcrepo.db`
4. 有变化就提交并推回本仓库

也就是说：**任意一个上游仓库发了新版本，这里很快就会自动跟上**，不需要手动操作。
`quiet-md-builds` / `godwit-builds` 在发布新 tag 的产物后还会主动 `repository_dispatch` 通知本仓库，
因此不用等到第二天的定时任务；想要立刻更新，也可以在 Actions 里点一次 `Update repo`。

## 本地手动更新

```sh
git clone https://github.com/mlfc666/MlfcRepo.git
cd MlfcRepo
scripts/update-repo.sh                 # 全部项目
scripts/update-repo.sh vscpush         # 只更新一个
```

需要 `gh`、`base-devel`（`makepkg`）、`libarchive`（`bsdtar`）、`pacman-contrib`。

## 新增一个项目

1. 在 `projects.tsv` 加一行：
   - 上游 release 直接带 `.pkg.tar.zst` → `kind=mirror`，填 `linux_amd64` / `linux_arm64` 资产的正则
     （某个架构上游不提供就写 `-`，这一栏会被跳过）
   - 只有 tar.gz/deb → `kind=pkgbuild`，并在 `packages/<name>/PKGBUILD` 写重打包脚本
2. 跑一次 `scripts/update-repo.sh <name>` 验证
3. 提交

## 说明

- 包**未签名**，所以用 `SigLevel = Optional TrustAll`。这是自建仓库的常规做法；
  要更严格可以自己签包后收紧 SigLevel。
- 上游仓库更新后，`pkgver` 跟随上游 release tag；上游没打 tag 的项目不会出现在这里。
- `quiet-md-builds` 和 `godwit-builds` 只跟上游正式 release tag，每天北京时间 00:00 检查一次，
  发现新 tag 才构建并发布；没有新 tag 时不会构建。
- 仓库只保留每个包的最新版本，旧包在更新时自动删除，避免 git 历史无限膨胀。
