# luci-app-daeuniverse

OpenWrt / ImmortalWrt（25.x，**apk** 体系）双核心透明代理套件：honk 与 dae 两个 eBPF 引擎共用一套 LuCI 界面与 `/etc/init.d/daeuniverse` 服务。

## 仓库组件

| 包名 | 类型 | 说明 |
| :--- | :--- | :--- |
| **`honk`** | 核心服务 | 取 [daeuniverse/honk](https://github.com/daeuniverse/honk)（上游）`v*` release 中版本最高的 `native-api` 变体（jemalloc）musl 静态 `honk-core`，装到 `/usr/bin/honk-core`，配置目录 `/etc/daeuniverse/honk/` |
| **`dae`** | 核心服务 | 取 [daeuniverse/dae](https://github.com/daeuniverse/dae)（上游）release 的预编译静态 `dae`（main 线，x86_64 为 v3 档位），装到 `/usr/bin/dae`，配置目录 `/etc/daeuniverse/dae/` |
| **`luci-app-daeuniverse`** | 管理界面 | 统一 LuCI 界面与 rpcd 服务，菜单项 **服务 → DAE Universe**；引擎由一键脚本按需安装 |

> [!NOTE]
> 两个核心均为 `x86_64` 与 `aarch64` 的 musl 静态二进制，包以 `@(x86_64||aarch64)` 限制架构。honk 包版本由 release 发布日派生（`2026.11.25` + tag 的 `beta.7` → `2026.11.25_beta7`）；dae 包版本即上游版本（`2.1.3`）。

## 安装

### 一键安装

```sh
curl -fsSL "https://raw.githubusercontent.com/189160/luci-app-daeuniverse/main/Auto_Install_Script.sh" | sh -s
```

无参数时安装 `honk` + `luci-app-daeuniverse` + 中文语言包（默认只装 honk 核心，dae 按需）；`sh -s dae` 追加安装 dae 核心；`sh -s honk dae` 两个都装；`sh -s luci-app-daeuniverse` 只装界面。脚本从 Release 取 `SHA256SUMS` 校验 apk，安装后补齐 geo 数据并刷新 LuCI 缓存。

脚本参数（见 `-h`）：`--repo <OWNER/REPO>`（或环境变量 `REPO`）、`--no-proxy`（关闭 GitHub 加速，直连下载）、`--gh-proxy [URL]`（加速前缀，默认 `https://ghfast.top`，或 `GH_PROXY`）、`--force`（版本相同时也强制重装）。

### 手动安装与启用

```sh
apk add honk dae luci-app-daeuniverse luci-i18n-daeuniverse-zh-cn

uci set daeuniverse.main.enabled=1
uci set daeuniverse.main.engine=honk   # 或 dae
uci commit daeuniverse
/etc/init.d/daeuniverse start
```

## UCI 与目录结构

```text
/etc/config/daeuniverse
  config main
      option enabled '0'          # 总开关：0 = 完全不跑引擎
      option engine 'honk'        # 激活引擎：honk | dae（单选，天然互斥）
  config honk
      option config_path '/etc/daeuniverse/honk'
  config dae
      option config_path '/etc/daeuniverse/dae'

/etc/daeuniverse/
├── honk/
│   ├── config.dae                # 主配置
│   ├── config.d/{api,dns,node,route}.dae
│   └── state/                    # 运行状态
└── dae/
    ├── config.dae                # 主配置
    └── config.d/{dns,node,route}.dae
```

日志：`/var/log/daeuniverse/honk.log`、`/var/log/daeuniverse/dae.log`。Doona 面板静态资源位于 `/etc/daeuniverse/doona/`（honk 引擎）。

## 迁移

旧 `luci-app-honk` / `luci-app-dae` 用户升级到本包时，首次启动会经 `uci-defaults` 自动迁移：读旧 `/etc/config/honk` / `/etc/config/dae` 确定总开关与激活引擎，把旧 `/etc/honk/`、`/etc/dae/` 的配置复制到 `/etc/daeuniverse/` 并替换路径，落 `/etc/daeuniverse/.migrated` 标记避免重复。

## 依赖

- **honk**：`ip-full`、`kmod-nft-queue`（另需 `kmod-sched-core`、`kmod-sched-bpf`、`kmod-veth`、`KERNEL_XDP_SOCKETS`）。
- **dae（main 线）**：`KERNEL_XDP_SOCKETS`（另需 `kmod-sched-core`、`kmod-sched-bpf`、`kmod-veth`）。
- **geo 数据**：规则引用 `geoip:` / `geosite:` 时需 `v2ray-geoip` / `v2ray-geosite`，honk 与 dae 都经 `DAE_LOCATION_ASSET=/usr/share/v2ray` 直读其原生位置，不建软链。
- **BTF**：两个引擎都是 eBPF CO-RE 程序，内核需开启 `CONFIG_DEBUG_INFO_BTF`（官方 24.10+ / 25.x 默认开启）。未开启时可安装但无法启动；CI 有 Assert 步骤保证产物不含 `vmlinux-btf` 依赖。

## 编译与发布

CI 用 [sbwml/openwrt-gh-action-sdk](https://github.com/sbwml/openwrt-gh-action-sdk) 的 OpenWrt SDK（默认 `openwrt-25.12`）编译 apk。Release 采用版本制单 tag `daeuniverse_<luci>_honk_<v>_dae_<v>`，一次发布同时带 honk、dae、luci-app-daeuniverse、luci-i18n-daeuniverse-zh-cn 四类资产，附 `SHA256SUMS`，保留最近 2 个 Release。

## 许可证

本仓库（LuCI 界面、脚本与配置）为 **AGPL-3.0-only**，全文见 [`LICENSE`](./LICENSE)。随包分发的 `honk-core` 二进制按 **GPL-3.0-only** 分发，`dae` 二进制按 **AGPL-3.0-only** 分发，许可出处为核心归档。

## 鸣谢

- [daeuniverse/honk](https://github.com/daeuniverse/honk) 与 [daeuniverse/dae](https://github.com/daeuniverse/dae) 及其贡献者
- [Zakkaus/doona](https://github.com/Zakkaus/doona)（面板来源）
- [QiuSimons/luci-app-daeuniverse](https://github.com/QiuSimons/luci-app-daeuniverse)（界面设计受其启发）
- [OpenWrt LuCI](https://github.com/openwrt/luci) 框架
